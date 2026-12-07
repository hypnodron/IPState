import Foundation
import Observation

public enum NetworkCondition: CaseIterable, Equatable, Sendable {
    case checking, online, offline, unreachable, lookupUnavailable
    public var description: String {
        switch self {
        case .checking: "Checking connection"
        case .online: "Internet connected"
        case .offline: "No network connection"
        case .unreachable: "Internet unreachable"
        case .lookupUnavailable: "IP lookup unavailable"
        }
    }
    public var symbol: String? {
        switch self {
        case .online: nil
        case .checking: "arrow.triangle.2.circlepath"
        case .offline: "wifi.slash"
        case .unreachable: "wifi.exclamationmark"
        case .lookupUnavailable: "questionmark.circle"
        }
    }
}

public protocol ConnectivityChecking: Sendable {
    func isInternetReachable() async -> Bool
}

public enum ConnectionChange: Equatable, Sendable {
    case lost, restored
}

public struct ConnectivityClient: ConnectivityChecking {
    public init() {}
    public func isInternetReachable() async -> Bool {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 3
        configuration.timeoutIntervalForResource = 4
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        do {
            let url = URL(string: "https://www.apple.com/library/test/success.html")!
            let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 3)
            let (data, response) = try await session.data(for: request)
            guard let response = response as? HTTPURLResponse, response.statusCode == 200,
                  response.url?.host == url.host, data.count <= 4096 else { return false }
            return String(decoding: data, as: UTF8.self).contains("Success")
        } catch {
            return false
        }
    }
}

@MainActor @Observable
public final class NetworkHealth {
    private enum PathState {
        case unknown(since: ContinuousClock.Instant)
        case available(since: ContinuousClock.Instant)
        case unavailable

        var lookupBoundary: ContinuousClock.Instant? {
            switch self {
            case .unknown(let since), .available(let since): since
            case .unavailable: nil
            }
        }
    }
    private enum ConnectionBaseline { case unknown, reachable, unreachable }
    private enum ProbeState {
        case idle
        case running(id: UUID, cooldown: Range<Duration>, task: Task<Bool, Never>)
        case cooldown(Range<Duration>)

        var task: Task<Bool, Never>? {
            if case .running(_, _, let task) = self { return task }
            return nil
        }
    }

    public private(set) var condition: NetworkCondition = .checking
    @ObservationIgnored public var onConnectionChange: (@MainActor (ConnectionChange) -> Void)?
    @ObservationIgnored private var connectionBaseline = ConnectionBaseline.unknown
    @ObservationIgnored private let client: any ConnectivityChecking
    @ObservationIgnored private let probeTime: () -> Duration
    @ObservationIgnored private var pathState = PathState.unknown(since: .now)
    @ObservationIgnored private var probeState = ProbeState.idle

    public convenience init(client: any ConnectivityChecking = ConnectivityClient()) {
        let origin = ContinuousClock.now
        self.init(client: client, probeTime: { origin.duration(to: .now) })
    }

    public convenience init(client: any ConnectivityChecking = ConnectivityClient(), now: @escaping () -> Date) {
        self.init(client: client, probeTime: { .seconds(now().timeIntervalSinceReferenceDate) })
    }

    private init(client: any ConnectivityChecking, probeTime: @escaping () -> Duration) {
        self.client = client
        self.probeTime = probeTime
    }

    public func resetConnectionBaseline() { connectionBaseline = .unknown }

    public func cancelPendingCheck() {
        probeState.task?.cancel()
        probeState = .idle
    }

    public func lookupSucceeded() {
        guard pathState.lookupBoundary != nil else { return }
        cancelPendingCheck()
        transition(to: .online)
    }

    public func pathChanged(available: Bool) {
        cancelPendingCheck()
        pathState = available ? .available(since: .now) : .unavailable
        transition(to: available ? .checking : .offline)
    }

    public func update(monitors: [IPMonitor]) async {
        guard let boundary = pathState.lookupBoundary, !Task.isCancelled, !monitors.isEmpty else { return }
        if monitors.contains(where: { $0.hasCurrentAddress(forPathSince: boundary) }) {
            lookupSucceeded()
            return
        }
        guard !monitors.contains(where: \.isRefreshing) else { return }
        switch probeState {
        case .running(_, _, let task): _ = await task.value; return
        case .cooldown(let window) where window.contains(probeTime()): return
        case .idle, .cooldown: break
        }
        _ = await probe()
    }

    public func checkRecovery() async -> Bool {
        guard condition == .unreachable, pathState.lookupBoundary != nil, !Task.isCancelled else { return false }
        return await probe()
    }

    private func probe() async -> Bool {
        if let task = probeState.task { return await task.value }
        let request = UUID()
        let startedAt = probeTime()
        let cooldown = startedAt..<(startedAt + .seconds(30))
        // The health check outlives any one refresh waiter; replacements share its result.
        let task = Task { [weak self, client] in
            let reachable = await client.isInternetReachable()
            guard let self else { return false }
            guard case .running(let current, let cooldown, _) = probeState, current == request,
                  !Task.isCancelled, pathState.lookupBoundary != nil else { return false }
            probeState = .cooldown(cooldown)
            transition(to: reachable ? .lookupUnavailable : .unreachable)
            return reachable
        }
        probeState = .running(id: request, cooldown: cooldown, task: task)
        return await task.value
    }

    private func transition(to next: NetworkCondition) {
        condition = next
        let baseline: ConnectionBaseline
        switch next {
        case .checking: return
        case .online, .lookupUnavailable: baseline = .reachable
        case .offline, .unreachable: baseline = .unreachable
        }
        let previous = connectionBaseline
        connectionBaseline = baseline
        guard previous != .unknown, previous != baseline else { return }
        onConnectionChange?(baseline == .reachable ? .restored : .lost)
    }
}

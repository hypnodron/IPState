import Foundation
import Observation
import Darwin

public protocol IPLookingUp: Sendable {
    func publicIPv4() async throws -> String
    func publicIPv6() async throws -> String
    func location(for ip: String) async throws -> IPLocation
}

public extension IPLookingUp {
    func publicIPv6() async throws -> String { throw LookupError.unavailable }
}

public struct IPChange: Equatable, Codable, Sendable {
    public let oldIP: String
    public let newIP: String
    public let family: IPFamily

    public init(oldIP: String, newIP: String, family: IPFamily = .ipv4) {
        self.oldIP = oldIP
        self.newIP = newIP
        self.family = family
    }
}

public enum RefreshInterval: Int, CaseIterable, Sendable {
    case off = 0, fiveSeconds = 5, tenSeconds = 10, thirtySeconds = 30
    case oneMinute = 60, fiveMinutes = 300, fifteenMinutes = 900

    public var label: String {
        switch self {
        case .off: "Off"
        case .fiveSeconds: "5 seconds"
        case .tenSeconds: "10 seconds"
        case .thirtySeconds: "30 seconds"
        case .oneMinute: "1 minute"
        case .fiveMinutes: "5 minutes"
        case .fifteenMinutes: "15 minutes"
        }
    }

    public func delay(afterFailures count: Int) -> TimeInterval? {
        guard self != .off else { return nil }
        let retryDelay = count > 0 ? min(5 * pow(2, Double(min(count - 1, 6))), 300) : 0
        return max(Double(rawValue), retryDelay)
    }
}

@MainActor @Observable
public final class IPMonitor {
    private enum Freshness { case current, stale }

    private enum AddressState {
        case idle(Freshness)
        case refreshing(id: UUID, freshness: Freshness)
        case offline

        var freshness: Freshness {
            switch self {
            case .idle(let freshness), .refreshing(_, let freshness): freshness
            case .offline: .stale
            }
        }

        var requestID: UUID? {
            if case .refreshing(let id, _) = self { return id }
            return nil
        }
    }

    private enum LocationState {
        case idle
        case resolving(address: String, id: UUID, task: Task<Void, Never>)

        var address: String? {
            if case .resolving(let address, _, _) = self { return address }
            return nil
        }
        var requestID: UUID? {
            if case .resolving(_, let id, _) = self { return id }
            return nil
        }
        var task: Task<Void, Never>? {
            if case .resolving(_, _, let task) = self { return task }
            return nil
        }
    }

    public let family: IPFamily
    public private(set) var ip: String?
    public private(set) var countryCode: String?
    public private(set) var city: String?
    public var isStale: Bool { addressState.freshness == .stale }
    public var isOffline: Bool {
        if case .offline = addressState { return true }
        return false
    }
    public var isRefreshing: Bool { addressState.requestID != nil }
    public private(set) var lastSuccess: Date?
    public private(set) var failureCount = 0
    public private(set) var lastError: String?
    public private(set) var lastLocationError: String?
    public var onChange: (@MainActor (IPChange) -> Void)?
    public var onAddressResolved: (@MainActor () -> Void)?
    /// Resolves each change with its own fresh or cached location, or nil when neither is available.
    public var onChangeWithLocation: (@MainActor (IPChange, IPLocation?) -> Void)?

    @ObservationIgnored private let client: any IPLookingUp
    private var addressState = AddressState.idle(.stale)
    @ObservationIgnored private let locationCache: IPLocationCache
    @ObservationIgnored private var pendingLocatedChange: IPChange?
    @ObservationIgnored private var locationState = LocationState.idle

    public init(client: any IPLookingUp, family: IPFamily = .ipv4, locationCache: IPLocationCache = IPLocationCache()) {
        self.client = client
        self.family = family
        self.locationCache = locationCache
    }

    public func refresh() async {
        let pending = await fetchAddress()
        await withTaskCancellationHandler {
            await pending?.value
        } onCancel: {
            pending?.cancel()
        }
    }

    public func refreshAddress() async {
        _ = await fetchAddress()
    }

    private func fetchAddress() async -> Task<Void, Never>? {
        guard !isOffline else { return nil }
        let request = UUID()
        addressState = .refreshing(id: request, freshness: addressState.freshness)
        defer {
            if case .refreshing(let current, let freshness) = addressState, current == request {
                addressState = .idle(freshness)
            }
        }

        let address: String
        do {
            let result = try await (family == .ipv4 ? client.publicIPv4() : client.publicIPv6())
            guard addressState.requestID == request, !Task.isCancelled else { return nil }
            guard let normalized = normalizedIPAddress(result, family: family) else { throw LookupError.invalidAddress }
            address = normalized
        } catch {
            guard addressState.requestID == request, !Task.isCancelled else { return nil }
            addressState = .refreshing(id: request, freshness: .stale)
            failureCount += 1
            lastError = error.localizedDescription
            return nil
        }

        let previous = ip
        if previous != address {
            cancelLocation()
            completeLocatedChange()
            guard addressState.requestID == request, !Task.isCancelled else { return nil }
        }
        ip = address
        let cached = locationCache.lookup(for: address)
        countryCode = cached.location?.countryCode
        city = cached.location?.city
        addressState = .refreshing(id: request, freshness: .current)
        lastSuccess = Date()
        failureCount = 0
        lastError = nil
        lastLocationError = nil

        if let previous, previous != address {
            let change = IPChange(oldIP: previous, newIP: address, family: family)
            pendingLocatedChange = change
            onChange?(change)
        }

        guard addressState.requestID == request, !Task.isCancelled else { return nil }
        onAddressResolved?()
        guard addressState.requestID == request, !Task.isCancelled else { return nil }
        switch cached {
        case .missing, .stale:
            if locationState.address != address { startLocation(for: address) }
        case .fresh:
            completeLocatedChange()
        }
        return locationState.task
    }

    private func startLocation(for address: String) {
        let request = UUID()
        let task = Task { [weak self, client] in
            do {
                let location = try await client.location(for: address)
                guard let self, locationState.requestID == request else { return }
                if !Task.isCancelled {
                    if let code = normalizedCountryCode(location.countryCode) {
                        let normalized = IPLocation(countryCode: code, city: location.city)
                        locationCache.store(normalized, for: address)
                        countryCode = code
                        city = normalized.city
                    } else {
                        lastLocationError = "Location data is unavailable. Try Refresh Now."
                    }
                }
            } catch {
                guard let self, locationState.requestID == request else { return }
                if !Task.isCancelled { lastLocationError = "Location lookup failed. Try Refresh Now." }
            }
            guard let self, locationState.requestID == request else { return }
            locationState = .idle
            completeLocatedChange()
        }
        locationState = .resolving(address: address, id: request, task: task)
    }

    private func cancelLocation() {
        locationState.task?.cancel()
        locationState = .idle
    }

    public func cancelRefresh(markStale: Bool = false) {
        // Finish interrupted changes with their own cached data instead of dropping alerts.
        completeLocatedChange()
        cancelLocation()
        if !isOffline { addressState = .idle(markStale ? .stale : addressState.freshness) }
    }

    private func completeLocatedChange() {
        guard let change = pendingLocatedChange else { return }
        pendingLocatedChange = nil
        onChangeWithLocation?(change, locationCache.location(for: change.newIP))
    }

    public func setOffline(_ offline: Bool) {
        failureCount = 0
        if offline {
            addressState = .offline
            cancelRefresh()
        } else if isOffline {
            addressState = .idle(.stale)
        }
    }
}

func isValidIPv4(_ value: String) -> Bool {
    var address = in_addr()
    return value.withCString { inet_pton(AF_INET, $0, &address) } == 1
}

func normalizedCountryCode(_ value: String?) -> String? {
    guard let value else { return nil }
    let code = value.uppercased()
    guard code.utf8.count == 2, code.utf8.allSatisfy({ (65...90).contains($0) }) else { return nil }
    return code
}

enum LookupError: LocalizedError {
    case invalidAddress, unavailable, invalidResponse

    var errorDescription: String? {
        switch self {
        case .invalidAddress: "The lookup service returned an invalid IP address."
        case .unavailable: "The lookup services are unavailable."
        case .invalidResponse: "The lookup service returned an invalid response."
        }
    }
}

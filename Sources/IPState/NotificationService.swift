import Foundation
import Observation
import UserNotifications
import IPStateCore

@MainActor
protocol NotificationCenterAccess: AnyObject {
    func setDelegate(_ delegate: any UNUserNotificationCenterDelegate)
    func authorizationStatus() async -> UNAuthorizationStatus
    func requestAuthorization() async throws
    func add(_ request: UNNotificationRequest) async throws
}

@MainActor
private final class SystemNotificationCenter: NotificationCenterAccess {
    private let center = UNUserNotificationCenter.current()
    func setDelegate(_ delegate: any UNUserNotificationCenterDelegate) { center.delegate = delegate }
    func authorizationStatus() async -> UNAuthorizationStatus { await center.notificationSettings().authorizationStatus }
    func requestAuthorization() async throws { _ = try await center.requestAuthorization(options: [.alert, .sound]) }
    func add(_ request: UNNotificationRequest) async throws { try await center.add(request) }
}

@MainActor @Observable
final class NotificationService: NSObject, UNUserNotificationCenterDelegate {
    private enum AuthorizationRequest {
        case idle
        case requesting(Task<Void, Never>)
    }

    private struct AuthorizationSnapshot {
        let status: UNAuthorizationStatus
        let revision: Int
    }

    enum TestState: Equatable {
        case idle, sending, sent, permissionRequired, failed(String)

        var message: String? {
            switch self {
            case .idle, .sending: nil
            case .sent: "Test notification sent. If no banner appears, check notification settings or Focus."
            case .permissionRequired: "Allow IP State in System Settings → Notifications, then try again."
            case .failed(let message): message
            }
        }
    }

    static func makeContent(title: String, info: IPNotificationInfo, thread: String,
                            previousIP: String? = nil, locale: Locale = .current) -> UNMutableNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = title
        content.subtitle = info.locationText(locale: locale)
        content.body = info.addressText
        if let previousIP { content.body += "\nPrevious: \(previousIP)" }
        content.threadIdentifier = thread
        content.sound = .default
        return content
    }
    private var authorizationSnapshot = AuthorizationSnapshot(status: .notDetermined, revision: 0)
    var authorization: UNAuthorizationStatus { authorizationSnapshot.status }
    private(set) var errorMessage: String?
    private(set) var testState = TestState.idle
    var testResult: String? { testState.message }
    var isSendingTest: Bool { testState == .sending }
    @ObservationIgnored private let center: any NotificationCenterAccess
    @ObservationIgnored private var authorizationRequest = AuthorizationRequest.idle
    @ObservationIgnored private var nextAuthorizationRevision = 0

    init(center: any NotificationCenterAccess = SystemNotificationCenter()) {
        self.center = center
        super.init()
        center.setDelegate(self)
    }

    func updateAuthorization() async {
        nextAuthorizationRevision += 1
        let revision = nextAuthorizationRevision
        let status = await center.authorizationStatus()
        guard revision > authorizationSnapshot.revision else { return }
        authorizationSnapshot = AuthorizationSnapshot(status: status, revision: revision)
    }

    func requestAuthorizationIfNeeded() async {
        guard !Task.isCancelled else { return }
        if case .idle = authorizationRequest { await updateAuthorization() }
        guard !Task.isCancelled else { return }
        if case .requesting(let task) = authorizationRequest {
            await task.value
            return
        }
        guard authorization == .notDetermined else { return }

        // The system prompt is shared and can outlive any one caller.
        let task = Task {
            defer { authorizationRequest = .idle }
            do {
                try await center.requestAuthorization()
                errorMessage = nil
            } catch {
                errorMessage = "Could not request notification permission: \(error.localizedDescription)"
            }
            await updateAuthorization()
        }
        authorizationRequest = .requesting(task)
        await task.value
    }

    func send(_ change: IPChange, location: IPLocation?) async {
        let info = IPNotificationInfo(ip: change.newIP, family: change.family, location: location)
        await send(Self.makeContent(title: "Public \(change.family.label) changed", info: info,
                                    thread: "ip-changes", previousIP: change.oldIP))
    }

    func send(_ change: ConnectionChange, info: IPNotificationInfo) async {
        let title = change == .lost ? "Internet connection lost" : "Internet connection restored"
        await send(Self.makeContent(title: title, info: info, thread: "connection-changes"))
    }

    private func send(_ content: UNMutableNotificationContent) async {
        await updateAuthorization()
        guard !Task.isCancelled, authorization == .authorized || authorization == .provisional else { return }
        do {
            try await deliver(content)
            errorMessage = nil
        } catch {
            guard !Task.isCancelled else { return }
            errorMessage = "Could not send the notification: \(error.localizedDescription)"
        }
    }

    func sendTest(_ info: IPNotificationInfo) async {
        guard !isSendingTest else { return }
        testState = .sending
        defer { if testState == .sending { testState = .idle } }
        await requestAuthorizationIfNeeded()
        guard !Task.isCancelled else { return }
        guard authorization == .authorized || authorization == .provisional else {
            testState = .permissionRequired
            return
        }
        do {
            try await deliver(Self.makeContent(title: "IP State test notification", info: info, thread: "test-notifications"))
            guard !Task.isCancelled else { return }
            errorMessage = nil
            testState = .sent
        } catch {
            guard !Task.isCancelled else { return }
            testState = .failed("Could not send the test notification: \(error.localizedDescription)")
        }
    }

    private func deliver(_ content: UNMutableNotificationContent) async throws {
        try Task.checkCancellation()
        try await center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }
}

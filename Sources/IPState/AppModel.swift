import Foundation
import Observation
import ServiceManagement
import IPStateCore

@MainActor
protocol LoginItemAccess {
    var status: SMAppService.Status { get }
    func register() throws
    func unregister() throws
}

extension SMAppService: LoginItemAccess {}

@MainActor @Observable
final class AppModel {
    private enum LifecycleState {
        case notStarted, awake, sleeping, stopped

        enum Event { case start, sleep, wake, stop }

        var acceptsEvents: Bool { self == .awake || self == .sleeping }
        // Manual refresh is allowed before lifecycle monitoring starts.
        var allowsWork: Bool { self == .notStarted || self == .awake }

        mutating func transition(on event: Event) -> Bool {
            switch (self, event) {
            case (.notStarted, .start), (.awake, .wake), (.sleeping, .wake): self = .awake
            case (.awake, .sleep), (.sleeping, .sleep): self = .sleeping
            case (.notStarted, .stop), (.awake, .stop), (.sleeping, .stop): self = .stopped
            default: return false
            }
            return true
        }
    }

    private enum RecoveryState {
        case idle
        case waiting(id: UUID, task: Task<Void, Never>)
        case checking(id: UUID, task: Task<Void, Never>)

        var task: Task<Void, Never>? {
            switch self {
            case .idle: nil
            case .waiting(_, let task), .checking(_, let task): task
            }
        }
    }

    private enum RefreshSchedule {
        case idle
        case waiting(id: UUID, task: Task<Void, Never>)
        case checking(id: UUID, task: Task<Void, Never>)

        func cancel() {
            switch self {
            case .idle: break
            case .waiting(_, let task), .checking(_, let task): task.cancel()
            }
        }
    }

    private enum LoginState {
        case observed(SMAppService.Status)
        case failed(status: SMAppService.Status, message: String)

        var status: SMAppService.Status {
            switch self {
            case .observed(let status), .failed(let status, _): status
            }
        }

        var message: String? {
            switch self {
            case .observed(.requiresApproval): "Allow IP State in System Settings → General → Login Items."
            case .observed: nil
            case .failed(_, let message): message
            }
        }
    }

    private enum AutomaticAuthorization {
        case idle
        case checking(Task<Void, Never>)
    }

    let ipv4: IPMonitor
    let ipv6: IPMonitor
    let preferences: Preferences
    let history: IPHistory
    @ObservationIgnored private let notificationOverride: NotificationService?
    @ObservationIgnored lazy var notifications = notificationOverride ?? NotificationService()
    let networkHealth: NetworkHealth
    private var loginState: LoginState
    var launchAtLogin: Bool { loginState.status == .enabled }
    var loginError: String? { loginState.message }
    private(set) var displayFamily: IPFamily = .ipv4

    @ObservationIgnored private let lifecycle: any AppLifecycleMonitoring
    @ObservationIgnored private let loginItem: any LoginItemAccess
    @ObservationIgnored private var refreshSchedules: [IPFamily: RefreshSchedule] = [:]
    @ObservationIgnored private var recoveryState = RecoveryState.idle
    @ObservationIgnored private let connectionAlerts = AlertQueue()
    @ObservationIgnored private let ipAlerts = AlertQueue()
    @ObservationIgnored private var pendingIPAlerts: [IPFamily: IPChange] = [:]
    @ObservationIgnored private var automaticAuthorization = AutomaticAuthorization.idle
    @ObservationIgnored private var lifecycleState = LifecycleState.notStarted
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void

    init(client: any IPLookingUp = LookupClient(), preferences: Preferences = Preferences(),
         networkHealth: NetworkHealth = NetworkHealth(), locationCache: IPLocationCache = IPLocationCache(),
         history: IPHistory = IPHistory(), notifications: NotificationService? = nil,
         lifecycle: any AppLifecycleMonitoring = SystemAppLifecycleMonitor(),
         loginItem: any LoginItemAccess = SMAppService.mainApp,
         sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        ipv4 = IPMonitor(client: client, family: .ipv4, locationCache: locationCache)
        ipv6 = IPMonitor(client: client, family: .ipv6, locationCache: locationCache)
        self.preferences = preferences
        self.networkHealth = networkHealth
        self.history = history
        self.notificationOverride = notifications
        self.lifecycle = lifecycle
        self.loginItem = loginItem
        loginState = .observed(loginItem.status)
        self.sleep = sleep
        for family in IPFamily.allCases {
            addressMonitor(for: family).onAddressResolved = { [weak self] in
                guard let self, lifecycleState.allowsWork else { return }
                displayFamily = .automatic(ipv4: ipv4, ipv6: ipv6, previous: displayFamily)
                networkHealth.lookupSucceeded()
                scheduleRecoveryCheck()
            }
        }
        preferences.onIntervalChange = { [weak self] in
            guard let self else { return }
            for family in IPFamily.allCases { scheduleNextCheck(for: family) }
            scheduleRecoveryCheck()
        }
    }

    var monitor: IPMonitor { addressMonitor(for: displayFamily) }

    func addressMonitor(for family: IPFamily) -> IPMonitor { family == .ipv4 ? ipv4 : ipv6 }

    var title: String {
        return preferences.menuBarLayout.title(
            ip: monitor.ip, countryCode: monitor.countryCode, stale: false, country: countryName,
            city: monitor.city, cityCode: preferences.cityCode(city: monitor.city, countryCode: monitor.countryCode),
            cityLimit: preferences.cityCharacterLimit, countryLimit: preferences.countryCharacterLimit
        )
    }

    var countryName: String {
        guard let code = monitor.countryCode else { return "Country unavailable" }
        return Locale.current.localizedString(forRegionCode: code) ?? code
    }

    var locationName: String {
        guard let city = monitor.city else { return countryName }
        return "\(city), \(countryName)"
    }

    func notificationInfo(markStale: Bool = false) -> IPNotificationInfo {
        IPNotificationInfo(monitor: monitor, markStale: markStale)
    }

    var notificationsEnabled: Bool {
        get { preferences.notifyChanges }
        set {
            preferences.notifyChanges = newValue
            if !newValue { cancelIPNotifications() }
            reconcileAutomaticAuthorization(requestIfNeeded: newValue)
        }
    }

    var connectionNotificationsEnabled: Bool {
        get { preferences.notifyConnectionChanges }
        set {
            preferences.notifyConnectionChanges = newValue
            if !newValue { cancelConnectionNotifications() }
            reconcileAutomaticAuthorization(requestIfNeeded: newValue)
        }
    }

    var anyNotificationsEnabled: Bool { preferences.notifyChanges || preferences.notifyConnectionChanges }

    func start() {
        guard lifecycleState.transition(on: .start) else { return }
        networkHealth.onConnectionChange = { [weak self] change in self?.notifyConnectionChange(change) }
        for family in IPFamily.allCases {
            addressMonitor(for: family).onChange = { [weak self] change in
                guard let self, lifecycleState.acceptsEvents else { return }
                history.record(change)
                // Capture eligibility before location enrichment can outlive the alert setting.
                pendingIPAlerts[change.family] = preferences.notifyChanges ? change : nil
            }
            addressMonitor(for: family).onChangeWithLocation = { [weak self] change, location in
                guard let self, lifecycleState.acceptsEvents else { return }
                notifyIPChange(change, location: location)
            }
        }
        lifecycle.start(networkChanged: { [weak self] online in
            guard let self, lifecycleState.acceptsEvents else { return }
            networkChanged(online: online)
        }, willSleep: { [weak self] in
            guard let self, lifecycleState.transition(on: .sleep) else { return }
            networkHealth.resetConnectionBaseline()
            cancelConnectionNotifications()
            cancelPendingWork()
            for family in IPFamily.allCases { addressMonitor(for: family).cancelRefresh() }
        }, didWake: { [weak self] online in
            guard let self, lifecycleState.transition(on: .wake) else { return }
            networkHealth.resetConnectionBaseline()
            networkChanged(online: online)
        })
        refresh()
        if anyNotificationsEnabled {
            reconcileAutomaticAuthorization(requestIfNeeded: true)
        } else {
            Task { [weak self] in
                guard let self, lifecycleState != .stopped else { return }
                await notifications.updateAuthorization()
            }
        }
    }

    func stop() {
        guard lifecycleState.transition(on: .stop) else { return }
        cancelAutomaticAuthorization()
        cancelIPNotifications()
        cancelConnectionNotifications()
        cancelPendingWork()
        for family in IPFamily.allCases { addressMonitor(for: family).cancelRefresh() }
        lifecycle.stop()
    }

    func refresh() {
        for family in IPFamily.allCases { refresh(family) }
    }

    private func refresh(_ family: IPFamily) {
        guard lifecycleState.allowsWork else { return }
        refreshSchedules[family]?.cancel()
        refreshSchedules[family] = .idle
        let monitor = addressMonitor(for: family)
        guard !monitor.isOffline else { return }
        let id = UUID()
        let task = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            await monitor.refreshAddress()
            guard !Task.isCancelled else { return }
            displayFamily = .automatic(ipv4: ipv4, ipv6: ipv6, previous: displayFamily)
            await networkHealth.update(monitors: [ipv4, ipv6])
            guard !Task.isCancelled,
                  case .checking(let current, _) = refreshSchedules[family], current == id else { return }
            refreshSchedules[family] = .idle
            scheduleNextCheck(for: family)
            scheduleRecoveryCheck()
        }
        refreshSchedules[family] = .checking(id: id, task: task)
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled { try loginItem.register() }
            else { try loginItem.unregister() }
            loginState = .observed(loginItem.status)
        } catch {
            loginState = .failed(status: loginItem.status,
                                 message: "Could not change launch at login: \(error.localizedDescription)")
        }
    }

    func syncLoginStatus() {
        let status = loginItem.status
        if status != loginState.status { loginState = .observed(status) }
    }

    private func reconcileAutomaticAuthorization(requestIfNeeded: Bool) {
        guard lifecycleState != .stopped, anyNotificationsEnabled else {
            cancelAutomaticAuthorization()
            return
        }
        guard requestIfNeeded, case .idle = automaticAuthorization else { return }
        automaticAuthorization = .checking(Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            await notifications.requestAuthorizationIfNeeded()
            if !Task.isCancelled { automaticAuthorization = .idle }
        })
    }

    private func cancelAutomaticAuthorization() {
        if case .checking(let task) = automaticAuthorization { task.cancel() }
        automaticAuthorization = .idle
    }

    private func notifyConnectionChange(_ change: ConnectionChange) {
        guard preferences.notifyConnectionChanges, lifecycleState == .awake else { return }
        let info = notificationInfo(markStale: change == .lost)
        connectionAlerts.enqueue { [weak self] in
            guard let self, !Task.isCancelled, lifecycleState == .awake, preferences.notifyConnectionChanges else { return }
            await notifications.send(change, info: info)
        }
    }

    private func notifyIPChange(_ change: IPChange, location: IPLocation?) {
        guard pendingIPAlerts[change.family] == change else { return }
        pendingIPAlerts[change.family] = nil
        guard preferences.notifyChanges, lifecycleState.acceptsEvents else { return }
        ipAlerts.enqueue { [weak self] in
            guard let self, !Task.isCancelled, lifecycleState.acceptsEvents, preferences.notifyChanges else { return }
            await notifications.send(change, location: location)
        }
    }

    private func cancelIPNotifications() {
        pendingIPAlerts.removeAll()
        ipAlerts.cancel()
    }

    private func cancelConnectionNotifications() {
        connectionAlerts.cancel()
    }

    private func networkChanged(online: Bool) {
        cancelPendingWork()
        networkHealth.pathChanged(available: online)
        for family in IPFamily.allCases {
            let monitor = addressMonitor(for: family)
            monitor.cancelRefresh(markStale: true)
            monitor.setOffline(!online)
        }
        if online { refresh() }
    }

    private func scheduleNextCheck(for family: IPFamily) {
        // A running check uses the latest interval when it finishes.
        if case .checking = refreshSchedules[family] { return }
        refreshSchedules[family]?.cancel()
        refreshSchedules[family] = .idle
        let monitor = addressMonitor(for: family)
        guard lifecycleState.allowsWork, !monitor.isOffline,
              let delay = preferences.interval.delay(afterFailures: monitor.failureCount) else { return }
        let id = UUID()
        let task = Task { [weak self, sleep] in
            do {
                try await sleep(.seconds(delay))
                try Task.checkCancellation()
            } catch {
                if let self, case .waiting(let current, _) = refreshSchedules[family], current == id {
                    refreshSchedules[family] = .idle
                }
                return
            }
            guard let self, case .waiting(let current, _) = refreshSchedules[family], current == id else { return }
            refreshSchedules[family] = .idle
            refresh(family)
        }
        refreshSchedules[family] = .waiting(id: id, task: task)
    }

    private func cancelPendingWork() {
        networkHealth.cancelPendingCheck()
        cancelRecoveryCheck()
        for schedule in refreshSchedules.values { schedule.cancel() }
        refreshSchedules.removeAll()
    }

    private func scheduleRecoveryCheck() {
        guard lifecycleState.allowsWork, preferences.interval != .off else {
            cancelRecoveryCheck()
            return
        }
        switch (networkHealth.condition, recoveryState) {
        case (.lookupUnavailable, .waiting):
            cancelRecoveryCheck()
            refresh()
            return
        case (.lookupUnavailable, .checking):
            // The active recovery check may share this probe and owns the fresh lookup.
            return
        case (.unreachable, .idle):
            break
        case (.unreachable, _):
            return
        default:
            cancelRecoveryCheck()
            return
        }
        let request = UUID()
        let task = Task { [weak self, sleep] in
            do {
                try await sleep(.seconds(3))
                try Task.checkCancellation()
            } catch {
                if let self, case .waiting(let current, _) = recoveryState, current == request {
                    recoveryState = .idle
                }
                return
            }
            guard let self, case .waiting(let current, let task) = recoveryState, current == request else { return }
            recoveryState = .checking(id: request, task: task)
            let recovered = await networkHealth.checkRecovery()
            guard !Task.isCancelled, case .checking(let current, _) = recoveryState, current == request else { return }
            recoveryState = .idle
            if recovered || networkHealth.condition == .lookupUnavailable { refresh() }
            else { scheduleRecoveryCheck() }
        }
        recoveryState = .waiting(id: request, task: task)
    }

    private func cancelRecoveryCheck() {
        recoveryState.task?.cancel()
        recoveryState = .idle
    }
}

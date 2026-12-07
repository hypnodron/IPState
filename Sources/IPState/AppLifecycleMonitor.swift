import AppKit
import Network

@MainActor
protocol AppLifecycleMonitoring: AnyObject {
    func start(networkChanged: @escaping @MainActor (Bool) -> Void,
               willSleep: @escaping @MainActor () -> Void,
               didWake: @escaping @MainActor (Bool) -> Void)
    func stop()
}

@MainActor
final class SystemAppLifecycleMonitor: AppLifecycleMonitoring {
    private enum State {
        case notStarted
        case monitoring(path: NWPathMonitor, observers: [NSObjectProtocol])
        case stopped
    }

    private var state = State.notStarted
    private let center: NotificationCenter

    init(center: NotificationCenter = NSWorkspace.shared.notificationCenter) { self.center = center }

    func start(networkChanged: @escaping @MainActor (Bool) -> Void,
               willSleep: @escaping @MainActor () -> Void,
               didWake: @escaping @MainActor (Bool) -> Void) {
        guard case .notStarted = state else { return }
        let pathMonitor = NWPathMonitor()
        pathMonitor.pathUpdateHandler = { [weak self] path in
            let online = path.status == .satisfied
            Task { @MainActor [weak self] in
                guard let self, case .monitoring = state else { return }
                networkChanged(online)
            }
        }
        var observers: [NSObjectProtocol] = []
        observers.append(center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, case .monitoring = state else { return }
                willSleep()
            }
        })
        observers.append(center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, case .monitoring(let pathMonitor, _) = state else { return }
                didWake(pathMonitor.currentPath.status == .satisfied)
            }
        })
        state = .monitoring(path: pathMonitor, observers: observers)
        pathMonitor.start(queue: DispatchQueue(label: "com.hypnodron.IPState.network"))
    }

    func stop() {
        let previous = state
        state = .stopped
        guard case .monitoring(let pathMonitor, let observers) = previous else { return }
        pathMonitor.pathUpdateHandler = nil
        pathMonitor.cancel()
        for observer in observers { center.removeObserver(observer) }
    }
}

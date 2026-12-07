import AppKit
import Combine
import Observation
import Sparkle

@MainActor @Observable
final class AppUpdater: NSObject, SPUUpdaterDelegate {
    enum StartupState: Equatable {
        case notStarted, started, failed(String)
    }

    private var checkAvailable = false
    var canCheckForUpdates: Bool { startupState == .started && checkAvailable }
    private(set) var automaticallyChecksForUpdates = false
    private(set) var startupState = StartupState.notStarted
    var errorMessage: String? {
        if case .failed(let message) = startupState { return message }
        return nil
    }
    var includesPreviewReleases: Bool {
        didSet {
            defaults.set(includesPreviewReleases, forKey: "includesPreviewReleases")
            if startupState == .started { updater.resetUpdateCycleAfterShortDelay() }
        }
    }

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var updater: SPUUpdater!
    @ObservationIgnored private var observations: [AnyCancellable] = []

    init(hostBundle: Bundle = .main, defaults: UserDefaults = .standard) {
        self.defaults = defaults
        includesPreviewReleases = defaults.bool(forKey: "includesPreviewReleases")
        super.init()
        let driver = SPUStandardUserDriver(hostBundle: hostBundle, delegate: nil)
        updater = SPUUpdater(hostBundle: hostBundle, applicationBundle: hostBundle, userDriver: driver, delegate: self)
        observations = [
            updater.publisher(for: \.canCheckForUpdates).sink { [weak self] in self?.checkAvailable = $0 },
            updater.publisher(for: \.automaticallyChecksForUpdates).sink { [weak self] in self?.automaticallyChecksForUpdates = $0 }
        ]
    }

    func start() {
        guard startupState != .started else { return }
        do {
            try updater.start()
            startupState = .started
        } catch {
            checkAvailable = false
            startupState = .failed("App updates are unavailable: \(error.localizedDescription)")
        }
    }

    func checkForUpdates() {
        guard canCheckForUpdates else { return }
        NSApplication.shared.activate(ignoringOtherApps: true)
        updater.checkForUpdates()
    }

    func setAutomaticChecks(_ enabled: Bool) {
        updater.automaticallyChecksForUpdates = enabled
    }

    func allowedChannels(for updater: SPUUpdater) -> Set<String> {
        includesPreviewReleases ? ["preview"] : []
    }
}

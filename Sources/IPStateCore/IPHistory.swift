import Foundation
import Observation

public struct IPHistoryEntry: Codable, Identifiable, Equatable, Sendable {
    public let id: UUID
    public let change: IPChange
    public let date: Date
}

@MainActor @Observable
public final class IPHistory {
    private enum State {
        case disabled
        case recording([IPHistoryEntry])
        case unreadable
        case saveFailed([IPHistoryEntry])

        var entries: [IPHistoryEntry] {
            switch self {
            case .disabled, .unreadable: []
            case .recording(let entries), .saveFailed(let entries): entries
            }
        }

        var errorMessage: String? {
            switch self {
            case .disabled, .recording: nil
            case .unreadable: "Saved IP history could not be read. Clear the history to reset it."
            case .saveFailed: "The latest IP history could not be saved."
            }
        }
    }

    private static let enabledKey = "keepIPHistory"
    private static let entriesKey = "ipHistory"
    private var state = State.disabled

    public var retentionLimit: Int {
        get { limit }
        set {
            let next = min(max(newValue, 1), 200)
            guard next != limit else { return }
            limit = next
            defaults.set(next, forKey: "ipHistoryLimit")
            if entries.count > next { save(Array(entries.prefix(next))) }
        }
    }
    private var limit: Int
    public var isEnabled: Bool {
        get {
            if case .disabled = state { return false }
            return true
        }
        set {
            guard newValue != isEnabled else { return }
            if newValue {
                state = .recording([])
                defaults.set(true, forKey: Self.enabledKey)
            } else {
                defaults.set(false, forKey: Self.enabledKey)
                defaults.removeObject(forKey: Self.entriesKey)
                state = .disabled
            }
        }
    }
    public var entries: [IPHistoryEntry] { state.entries }
    public var errorMessage: String? { state.errorMessage }
    @ObservationIgnored private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        limit = min(max(defaults.object(forKey: "ipHistoryLimit") as? Int ?? 20, 1), 200)
        guard defaults.bool(forKey: Self.enabledKey) else {
            // Complete an opt-out that stopped before the saved entries were removed.
            defaults.removeObject(forKey: Self.entriesKey)
            return
        }
        state = .recording([])
        guard let data = defaults.data(forKey: Self.entriesKey) else { return }
        do {
            let saved = try JSONDecoder().decode([IPHistoryEntry].self, from: data)
            if saved.count > limit {
                save(Array(saved.prefix(limit)))
            } else {
                state = .recording(saved)
            }
        } catch {
            state = .unreadable
        }
    }

    public func record(_ change: IPChange, at date: Date = .now) {
        guard isEnabled else { return }
        var next = entries
        next.insert(IPHistoryEntry(id: UUID(), change: change, date: date), at: 0)
        save(Array(next.prefix(limit)))
    }

    private func save(_ entries: [IPHistoryEntry]) {
        do {
            defaults.set(try JSONEncoder().encode(entries), forKey: Self.entriesKey)
            state = .recording(entries)
        } catch {
            state = .saveFailed(entries)
        }
    }

    public func clear() {
        defaults.removeObject(forKey: Self.entriesKey)
        if isEnabled { state = .recording([]) }
    }
}

import Foundation

@MainActor
public final class IPLocationCache {
    enum Lookup {
        case missing, fresh(IPLocation), stale(IPLocation)

        var location: IPLocation? {
            switch self {
            case .missing: nil
            case .fresh(let location), .stale(let location): location
            }
        }
    }

    private struct Entry: Codable {
        let countryCode: String
        let city: String?
        let storedAt: Date
    }
    private static let key = "ipLocationCache.v1"
    private static let refreshAge: TimeInterval = 24 * 60 * 60
    private static let maximumAge: TimeInterval = 7 * 24 * 60 * 60
    private var entries: [String: Entry] = [:]
    private let defaults: UserDefaults?
    private let now: () -> Date

    public init(defaults: UserDefaults? = nil, now: @escaping () -> Date = Date.init) {
        self.defaults = defaults
        self.now = now
        if let data = defaults?.data(forKey: Self.key), data.count <= 65_536,
           let saved = try? JSONDecoder().decode([String: Entry].self, from: data) {
            entries = saved
        }
        prune()
        persist()
    }

    public func location(for ip: String) -> IPLocation? {
        lookup(for: ip).location
    }

    func lookup(for ip: String) -> Lookup {
        guard let address = normalizedIPAddress(ip), let entry = entries[address] else { return .missing }
        let result = classify(entry)
        if case .missing = result {
            entries.removeValue(forKey: address)
            persist()
        }
        return result
    }

    public func needsRefresh(for ip: String) -> Bool {
        if case .fresh = lookup(for: ip) { return false }
        return true
    }

    public func store(_ location: IPLocation, for ip: String) {
        guard let address = normalizedIPAddress(ip), let code = normalizedCountryCode(location.countryCode) else { return }
        entries[address] = Entry(countryCode: code, city: location.city, storedAt: now())
        prune()
        persist()
    }

    private func classify(_ entry: Entry) -> Lookup {
        let age = now().timeIntervalSince(entry.storedAt)
        guard age >= -1, age < Self.maximumAge,
              normalizedCountryCode(entry.countryCode) == entry.countryCode else { return .missing }
        let location = IPLocation(countryCode: entry.countryCode, city: entry.city)
        return age < Self.refreshAge ? .fresh(location) : .stale(location)
    }

    private func prune() {
        entries = entries.filter {
            guard normalizedIPAddress($0.key) == $0.key else { return false }
            if case .missing = classify($0.value) { return false }
            return true
        }
        if entries.count > 100 {
            let oldest = entries.sorted { $0.value.storedAt < $1.value.storedAt }.prefix(entries.count - 100)
            for entry in oldest { entries.removeValue(forKey: entry.key) }
        }
    }

    private func persist() {
        guard let defaults else { return }
        if entries.isEmpty { defaults.removeObject(forKey: Self.key) }
        else if let data = try? JSONEncoder().encode(entries) { defaults.set(data, forKey: Self.key) }
    }
}

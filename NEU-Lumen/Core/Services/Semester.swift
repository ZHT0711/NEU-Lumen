import Foundation
import Observation

/// The active account owns one list of personal calibrations. Published dates are separate.
@Observable
final class SemesterSettings {
    static let shared = SemesterSettings()
    var configuration: SemesterConfiguration { configurations.last ?? .bundled }
    private(set) var configurations: [SemesterConfiguration] = []
    var isCustomized: Bool { !configurations.isEmpty }
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var account = ""
    @ObservationIgnored private var persistedData: Data?
    private static let storageLock = NSRecursiveLock()

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }
    private var key: String { "lumen.semester." + account }

    func activate(account: String) {
        withStorageLock {
            guard self.account != account else { return }
            self.account = account
            let data = account.isEmpty ? nil : defaults.data(forKey: key)
            let loaded = data.flatMap(Self.decodeConfigurations) ?? []
            persistedData = data
            configurations = loaded
        }
    }

    @discardableResult
    func save(_ value: SemesterConfiguration, replacing original: SemesterConfiguration? = nil) -> Bool {
        withStorageLock {
            guard !account.isEmpty,
                  defaults.data(forKey: key) == persistedData,
                  SemesterConfiguration.isValidSet([value]) else { return false }
            var updated = configurations
            if let original {
                guard let index = updated.firstIndex(of: original) else { return false }
                updated.remove(at: index)
            } else if let index = updated.firstIndex(of: value) {
                updated.remove(at: index)
            }
            updated.append(value)
            if updated == configurations { return true }
            guard SemesterConfiguration.isValidSet(updated),
                  let data = try? JSONEncoder().encode(updated) else { return false }
            persist(data, configurations: updated)
            return true
        }
    }

    func remove(_ original: SemesterConfiguration) -> Bool {
        withStorageLock {
            guard !account.isEmpty,
                  defaults.data(forKey: key) == persistedData,
                  let index = configurations.firstIndex(of: original) else { return false }
            var updated = configurations
            updated.remove(at: index)
            guard SemesterConfiguration.isValidSet(updated),
                  let data = try? JSONEncoder().encode(updated) else { return false }
            persist(data, configurations: updated)
            return true
        }
    }

    func restore(_ values: [SemesterConfiguration]) -> Bool {
        withStorageLock {
            guard !account.isEmpty,
                  defaults.data(forKey: key) == persistedData,
                  SemesterConfiguration.isValidSet(values),
                  let data = try? JSONEncoder().encode(values) else { return false }
            persist(data, configurations: values)
            return true
        }
    }

    func isActive(for account: String) -> Bool {
        withStorageLock { !account.isEmpty && self.account == account }
    }

    func reset() {
        withStorageLock {
            guard !account.isEmpty, defaults.data(forKey: key) == persistedData else { return }
            defaults.removeObject(forKey: key)
            persistedData = nil
            configurations = []
        }
    }

    private func persist(_ data: Data, configurations: [SemesterConfiguration]) {
        defaults.set(data, forKey: key)
        persistedData = data
        self.configurations = configurations
    }

    private func withStorageLock<T>(_ body: () -> T) -> T {
        Self.storageLock.lock()
        defer { Self.storageLock.unlock() }
        return body()
    }

    private static func decodeConfigurations(_ data: Data) -> [SemesterConfiguration]? {
        let decoder = JSONDecoder()
        if let values = try? decoder.decode([SemesterConfiguration].self, from: data),
           SemesterConfiguration.isValidSet(values) {
            return values
        }
        if let value = try? decoder.decode(SemesterConfiguration.self, from: data), value.isValid {
            return [value]
        }
        return nil
    }
}

import Foundation

// The runner appends the store's activate, accepts and persist methods. Only the
// disk and WebKit boundaries are replaced. Use the real manifest codec on synthetic files.
private final class BrowserDownloadFiles {
    static func accountKey(_ account: String) -> String { account }
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var events: [String] = []
    var failLoad = false, failSave = false

    func url(_ account: String) -> URL { root.appendingPathComponent(account + ".json") }
    func load(account: String) throws -> BrowserDownloadManifest {
        events.append("load " + account)
        if failLoad { throw CocoaError(.fileReadUnknown) }
        return try BrowserDownloadManifest.decode(Data(contentsOf: url(account)))
    }
    func save(_ records: [BrowserDownloadRecord], account: String) throws {
        let states = records.map { $0.state.rawValue }.joined(separator: ",")
        events.append("save " + account + " " + (states.isEmpty ? "empty" : states))
        if failSave { throw CocoaError(.fileWriteUnknown) }
        try BrowserDownloadManifest(records: records).encoded().write(to: url(account), options: .atomic)
    }
    func finish(_ record: BrowserDownloadRecord, account: String, requirePDF: Bool) throws -> Int64 {
        events.append("check " + account)
        return record.receivedBytes
    }
    func remove(_ id: UUID, account: String) throws { events.append("remove " + account) }
}

@main @MainActor private final class ActivationProbe {
    private let files = BrowserDownloadFiles()
    private var records: [BrowserDownloadRecord] = [], ready = false, accountKey: String?, storageError: String?
    private var sessionEpoch: UUID?, scope = UUID(), progressTask: Task<Void, Never>?
    private var jobs: [UUID: UUID] = [:], pending: Set<UUID> = []
    private var failures: [String] = []

    private func stop(_ oldScope: UUID) {
        check(scope != oldScope && jobs.isEmpty && pending.isEmpty, "invalidation must precede stop")
        files.events.append("stop")
    }
    private func check(_ ok: Bool, _ label: String) {
        if !ok { failures.append(label) }
    }
    private func expect(_ label: String, _ events: [String]) {
        check(files.events == events, label + " got " + String(describing: files.events))
        files.events.removeAll()
    }

    static func main() throws {
        let probe = ActivationProbe()
        try probe.exercise()
        if !probe.failures.isEmpty {
            for failure in probe.failures { print("FAIL: " + failure) }
            exit(1)
        }
        print("PASS: manifest read failures, retries, login epochs, account switches and persisted records")
    }

    private func exercise() throws {
        try FileManager.default.createDirectory(at: files.root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: files.root) }
        var saved = BrowserDownloadRecord(filename: "saved.pdf")
        saved.state = .completed
        let original = try BrowserDownloadManifest(records: [saved]).encoded()
        let other = try BrowserDownloadManifest(records: []).encoded()
        let login = UUID()
        let restore = ["load A", "check A", "save A completed"]
        for mode in ["logout", "switch", "relogin", "retry"] {
            try original.write(to: files.url("A"))
            try other.write(to: files.url("B"))
            files.failLoad = true
            activate(account: "A", epoch: login)
            let failedScope = scope
            check(!accepts(failedScope) && storageError != nil && records.isEmpty, "failed activation admitted writes")
            expect(mode, ["load A"])
            files.failLoad = false
            switch mode {
            case "logout":
                activate(account: nil)
                expect(mode, [])
            case "switch":
                activate(account: "B")
                expect(mode, ["load B", "save B empty"])
            default:
                activate(account: "A", epoch: mode == "retry" ? login : UUID())
                expect(mode, restore)
                check(accepts(scope) && records == [saved] && storageError == nil, mode + " did not restore A")
            }
            check(!accepts(failedScope), mode + " revived an old scope")
            let restored = try BrowserDownloadManifest.decode(Data(contentsOf: files.url("A")))
            check(restored.records == [saved], mode + " lost the original manifest")
            activate(account: nil)
            files.events.removeAll()
        }

        let damaged = Data("{broken".utf8)
        try damaged.write(to: files.url("A"))
        activate(account: "A", epoch: login)
        activate(account: "A")
        activate(account: nil)
        expect("repeated decode failure", ["load A", "load A"])
        let remaining = try Data(contentsOf: files.url("A"))
        check(remaining == damaged, "corrupt bytes replaced on logout")

        try original.write(to: files.url("A"))
        files.failSave = true
        activate(account: "A", epoch: login)
        check(!accepts(scope) && storageError != nil, "failed activation write was ignored")
        files.failSave = false
        activate(account: "A", epoch: login)
        expect("retry after activation write failed", restore + restore)
        let activeScope = scope
        activate(account: "A")
        activate(account: "A", epoch: login)
        expect("same ready login", [])
        check(accepts(activeScope) && storageError == nil, "active scope changed during no-op")

        let partial = BrowserDownloadRecord(filename: "partial.bin")
        records.append(partial)
        jobs[partial.id] = activeScope
        pending.insert(UUID())
        check(persist(), "active download was not persisted")
        activate(account: "B")
        expect("switch", ["save A completed,downloading", "save A completed,interrupted", "stop", "load B", "save B empty"])
        check(records.isEmpty && !accepts(activeScope), "A leaked into B")
        activate(account: "A", epoch: login)
        expect("return", ["save B empty", "load A", "check A", "save A completed,interrupted"])
        let beforeLogin = scope
        activate(account: "A", epoch: UUID())
        expect("fresh login", ["save A completed,interrupted", "load A", "check A", "save A completed,interrupted"])
        check(!accepts(beforeLogin) && accepts(scope) && records.first == saved && records.last?.id == partial.id &&
              records.last?.state == .interrupted && records.last?.finishedAt != nil, "persisted history after fresh login")

        // An ordinary write error cannot invalidate a successfully loaded in-memory manifest.
        files.failSave = true
        records[1].state = .cancelled
        check(!persist() && storageError != nil, "expected a transient persistence error")
        files.failSave = false
        activate(account: "A")
        activate(account: nil)
        expect("retry dirty history on logout", ["save A completed,cancelled", "save A completed,cancelled"])
        let final = try BrowserDownloadManifest.decode(Data(contentsOf: files.url("A")))
        check(final.records.last?.state == .cancelled, "logout lost the last in-memory update")
    }
}

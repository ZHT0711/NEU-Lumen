import Foundation

// The runner appends the store's account and file lifecycle methods. Only the
// disk and WebKit boundaries are replaced. Use the real manifest codec on synthetic files.
private final class BrowserDownloadFiles {
    static func accountKey(_ account: String) -> String { account }
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var events: [String] = []
    var failLoad = false, failSave = false
    var checkError: CocoaError.Code?
    var unavailableID: UUID?
    var failRemove = false
    var removed: Set<UUID> = []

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
        if let checkError, unavailableID == nil || unavailableID == record.id { throw CocoaError(checkError) }
        if removed.contains(record.id) { throw CocoaError(.fileReadNoSuchFile) }
        if requirePDF { return Int64(try Data(contentsOf: fileURL(record, account: account)).count) }
        return record.receivedBytes
    }
    func prepare(_ record: BrowserDownloadRecord, account: String) throws -> URL {
        try fileURL(record, account: account)
    }
    func fileURL(_ record: BrowserDownloadRecord, account: String) throws -> URL {
        root.appendingPathComponent(record.id.uuidString)
    }
    func remove(_ id: UUID, account: String) throws {
        events.append("remove " + account)
        if failRemove { throw CocoaError(.fileWriteUnknown) }
        removed.insert(id)
    }
    func removePartials(_ ids: [UUID], account: String) throws {
        for id in ids where !removed.contains(id) { try remove(id, account: account) }
    }
}

@main @MainActor private final class ActivationProbe {
    private let files = BrowserDownloadFiles()
    private var records: [BrowserDownloadRecord] = [], ready = false, accountKey: String?, storageError: String?
    private var sessionEpoch: UUID?, scope = UUID(), progressTask: Task<Void, Never>?
    private typealias Job = (id: UUID, scope: UUID)
    private var jobs: [UUID: Job] = [:], pending: Set<UUID> = []
    private var failures: [String] = []

    private func stop(_ job: Job) {
        check(scope != job.scope && jobs.isEmpty && pending.isEmpty, "invalidation must precede stop")
        files.events.append("stop")
    }
    private func stopProgressIfIdle() {}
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
        jobs[partial.id] = (partial.id, activeScope)
        pending.insert(UUID())
        check(persist(), "active download was not persisted")
        activate(account: "B")
        expect("switch", ["save A completed,downloading", "save A completed,interrupted", "stop", "load B", "save B empty"])
        check(records.isEmpty && !accepts(activeScope), "A leaked into B")
        activate(account: "A", epoch: login)
        expect("return", ["save B empty", "load A", "remove A", "check A", "save A completed,interrupted"])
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

        // The process can terminate after a cancel or account change persists, before
        // WebKit invokes its cancellation completion. Neither file is a resumable download.
        var cancelled = BrowserDownloadRecord(filename: "cancelled.bin")
        cancelled.state = .cancelled
        var interrupted = BrowserDownloadRecord(filename: "interrupted.bin")
        interrupted.state = .interrupted
        interrupted.finishedAt = Date(timeIntervalSince1970: 123)
        let abandoned = [saved, cancelled, interrupted]
        let originalStates = try BrowserDownloadManifest(records: abandoned).encoded()
        try originalStates.write(to: files.url("A"))
        files.failRemove = true
        activate(account: "A", epoch: login)
        check(!accepts(scope) && storageError != nil, "failed cleanup did not protect the manifest")
        let untouched = try Data(contentsOf: files.url("A"))
        check(untouched == originalStates, "partial cleanup failure rewrote history")
        files.failRemove = false
        activate(account: "A", epoch: login)
        check(accepts(scope) && records == abandoned, "restart changed terminal download history")
        check(files.removed.isSuperset(of: [cancelled.id, interrupted.id]) && !files.removed.contains(saved.id),
              "late-cancelled and interrupted bytes must be removed without touching a complete file")
        activate(account: nil)

        activate(account: "A", epoch: login)
        files.failSave = true
        check(!persist() && storageError != nil, "retry setup should reject write")
        files.failSave = false
        check(persist() && storageError == nil, "successful retry still claims unsaved records")
        activate(account: nil)

        var readable = BrowserDownloadRecord(filename: "readable.pdf")
        readable.state = .completed
        let pair = try BrowserDownloadManifest(records: [saved, readable]).encoded()
        for error in [CocoaError.Code.fileReadNoPermission, .fileWriteUnknown] {
            try pair.write(to: files.url("A"))
            files.unavailableID = saved.id
            files.checkError = error
            activate(account: "A", epoch: login)
            let kept = try Data(contentsOf: files.url("A"))
            check(kept == pair, "temporary file check error overwrote completed history: \(error)")
            check(storageError != nil && !accepts(scope), "incomplete validation admitted new downloads")
            check(previewURL(for: saved.id) == nil && previewURL(for: readable.id) != nil,
                  "temporary file check error hid unrelated readable file")
            files.checkError = nil
            files.unavailableID = nil
            activate(account: "A", epoch: login)
            check(accepts(scope) && records == [saved, readable] && previewURL(for: saved.id) != nil,
                  "file stayed missing after recovery: \(error)")
            activate(account: nil)
        }

        for error in [CocoaError.Code.fileReadNoSuchFile, .fileNoSuchFile] {
            try original.write(to: files.url("A"))
            files.checkError = error
            activate(account: "A", epoch: login)
            check(accepts(scope) && records.first?.state == .failed && records.first?.failure == .missingFile,
                  "missing file blocked activation: \(error)")
            files.checkError = nil
            activate(account: nil)
        }

        try original.write(to: files.url("A"))
        activate(account: "A", epoch: login)
        files.failRemove = true
        delete(saved.id)
        check(storageError != nil && records == [saved] && previewURL(for: saved.id) != nil,
              "failed removal lost the usable file")
        check(persist() && storageError != nil, "unrelated manifest write hid a file removal failure")
        files.failRemove = false
        files.failSave = true
        delete(saved.id)
        check(storageError != nil && records.first?.state != .completed && previewURL(for: saved.id) == nil,
              "removed file still shown as completed after manifest write failed")
        files.failSave = false
        delete(saved.id)
        let afterRetry = try BrowserDownloadManifest.decode(Data(contentsOf: files.url("A")))
        check(records.isEmpty && afterRetry.records.isEmpty && storageError == nil, "delete retry left stale error or history")

        let pdf = Data("%PDF-offline".utf8)
        files.checkError = .fileWriteUnknown
        check(!saveWebpagePDF(pdf, title: "课程", scope: scope) && storageError != nil, "expected failed PDF save")
        files.checkError = nil
        check(saveWebpagePDF(pdf, title: "课程", scope: scope) && storageError == nil && records.count == 1 &&
              records.first?.receivedBytes == Int64(pdf.count), "PDF retry left a stale error or duplicate item")

        // A failed registration must not grow the list past what deleting one row can repair.
        records = (0..<10_000).map { _ in
            var item = BrowserDownloadRecord(filename: "fixture")
            item.state = .cancelled
            return item
        }
        check(persist(), "could not seed a full manifest")
        let toFree = records[0].id
        for _ in 0..<2 {
            check(!saveWebpagePDF(pdf, title: "课程", scope: scope), "download exceeded the manifest limit")
        }
        check(records.count == 10_000 && storageError != nil, "failed registrations overflowed the list")
        delete(toFree)
        let smaller = try BrowserDownloadManifest.decode(Data(contentsOf: files.url("A")))
        check(smaller.records.count == 9_999 && !smaller.records.contains { $0.id == toFree },
              "deletion stopped working after repeated retries")
        check(saveWebpagePDF(pdf, title: "课程", scope: scope) && records.count == 10_000 && storageError == nil,
              "freed slot could not be reused")
    }
}

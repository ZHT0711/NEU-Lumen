import Foundation

// Mirrors the existing schedule fixture's single URL dependency, not a live service.
enum PortalClient { static let portalBase = "https://example.invalid/portal" }

@main struct PlannerPrivacyFixture {
    @MainActor static func main() throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: root) }

        func expect(_ condition: Bool, _ message: String) {
            precondition(condition, message)
        }
        func expectEventChanged(_ result: PlannerEventStore.SaveResult, _ message: String) {
            guard case .eventChanged = result else { preconditionFailure(message) }
        }
        func expectStorageUnavailable(_ result: PlannerEventStore.SaveResult, _ message: String) {
            guard case .storageUnavailable = result else { preconditionFailure(message) }
        }
        func event(_ name: String) -> PlannerEvent {
            PlannerEvent(name: name, dateIso: "2026-12-01", startMinutes: 500, endMinutes: 550)
        }

        let legacy = root.appendingPathComponent("planner-events.json")
        let bytes = try JSONEncoder().encode([event("unassigned")])
        try bytes.write(to: legacy)
        let a = event("A"), b = event("B")
        let store = PlannerEventStore(root: root)
        store.activate(account: "fixture-A")
        expect(store.isActive(for: "fixture-A") && store.events.isEmpty, "A did not start empty")
        expect(store.add(a), "A add failed")
        store.activate(account: "fixture-B")
        expect(!store.isActive(for: "fixture-A") && store.isActive(for: "fixture-B") && store.events.isEmpty,
               "B leaked A events")
        try store.restore([b])
        store.activate(account: nil)
        expect(!store.add(a), "logout add succeeded")
        expect(store.events.isEmpty && !store.isActive(for: "fixture-B"), "logout retained events")
        do {
            try store.restore([a])
            preconditionFailure("Unauthenticated restore was accepted")
        } catch {}
        let afterRestart = PlannerEventStore(root: root)
        expect(afterRestart.events.isEmpty, "inactive restart showed events")
        afterRestart.activate(account: "fixture-A")
        expect(afterRestart.events == [a], "A did not persist across restart")
        afterRestart.activate(account: "fixture-B")
        expect(afterRestart.events == [b], "B did not persist across restart")

        let editor = PlannerEventStore(root: root)
        editor.activate(account: "fixture-A")
        let leading = event("Leading"), trailing = event("Trailing")
        try editor.restore([leading, a, trailing])
        let baselineRevision = editor.revision
        let expectedOrder = [leading.id, a.id, trailing.id]

        var firstEdit = a
        firstEdit.name = "A edited"
        firstEdit.dateIso = "2026-12-02"
        firstEdit.startMinutes = 1439
        firstEdit.endMinutes = 1440
        firstEdit.room = "Room 1"
        firstEdit.note = "First revision"
        guard case .saved = editor.replace(a, with: firstEdit) else {
            preconditionFailure("valid edit was rejected")
        }
        expect(editor.events == [leading, firstEdit, trailing], "edit changed event order or payload")
        expect(editor.events.map(\.id) == expectedOrder, "edit changed stable IDs or position")
        expect(editor.revision == baselineRevision + 1, "edit did not advance revision once")

        var lateCopy = firstEdit
        lateCopy.name = "Late copy"
        lateCopy.note = "From an older editor"
        guard case .saved = editor.replace(firstEdit, with: lateCopy) else {
            preconditionFailure("second valid edit was rejected")
        }
        let settledEvents = [leading, lateCopy, trailing]
        let settledRevision = editor.revision
        expect(editor.events == settledEvents && editor.events.map(\.id) == expectedOrder,
               "second edit did not preserve position")
        expect(settledRevision == baselineRevision + 2, "second edit revision mismatch")

        var staleFromOriginal = lateCopy
        staleFromOriginal.name = "Stale original"
        expectEventChanged(editor.replace(a, with: staleFromOriginal), "original value changed but overwrite succeeded")
        expect(editor.events == settledEvents && editor.revision == settledRevision,
               "stale original mutated memory or revision")

        var staleLate = lateCopy
        staleLate.name = "Stale late copy"
        expectEventChanged(editor.replace(firstEdit, with: staleLate), "late copy overwrote newer event")
        expect(editor.events == settledEvents && editor.revision == settledRevision,
               "late copy mutated memory or revision")

        var replacedID = lateCopy
        replacedID.id = "different-id"
        expectEventChanged(editor.replace(lateCopy, with: replacedID), "ID replacement was accepted")
        expect(editor.events == settledEvents && editor.revision == settledRevision,
               "ID replacement mutated memory or revision")

        var nonCustom = lateCopy
        nonCustom.kind = "course"
        expectEventChanged(editor.replace(lateCopy, with: nonCustom), "non-custom edit was accepted")
        var nonDeletable = lateCopy
        nonDeletable.deletable = false
        expectEventChanged(editor.replace(lateCopy, with: nonDeletable), "non-deletable edit was accepted")
        expect(editor.events == settledEvents && editor.revision == settledRevision,
               "editable custom guards mutated memory or revision")

        let invalidTimes: [(date: String, start: Int, end: Int)] = [
            ("2026-02-30", 500, 550),
            ("2026-12-1", 500, 550),
            ("2026-12-01 ", 500, 550),
            ("2026-12-01", -1, 10),
            ("2026-12-01", 1440, 1441),
            ("2026-12-01", 600, 600),
            ("2026-12-01", 650, 600),
            ("2026-12-01", 1439, 1441),
            ("2026-12-01", .max, .max),
        ]
        for invalid in invalidTimes {
            var candidate = lateCopy
            candidate.dateIso = invalid.date
            candidate.startMinutes = invalid.start
            candidate.endMinutes = invalid.end
            expectEventChanged(editor.replace(lateCopy, with: candidate),
                               "invalid time accepted: \(invalid.date) \(invalid.start)-\(invalid.end)")
            expect(editor.events == settledEvents && editor.revision == settledRevision,
                   "invalid time mutated memory or revision")
        }

        let editedRestart = PlannerEventStore(root: root)
        editedRestart.activate(account: "fixture-A")
        expect(editedRestart.events == settledEvents, "edit did not persist across restart")

        let foreignEditor = PlannerEventStore(root: root)
        foreignEditor.activate(account: "fixture-B")
        let bEvents = foreignEditor.events
        let bRevision = foreignEditor.revision
        var crossAccountEdit = lateCopy
        crossAccountEdit.name = "Cross-account edit"
        expectEventChanged(foreignEditor.replace(lateCopy, with: crossAccountEdit),
                           "edit wrote into another account")
        expect(foreignEditor.events == bEvents && foreignEditor.revision == bRevision,
               "cross-account edit mutated B memory or revision")

        foreignEditor.activate(account: nil)
        let loggedOutRevision = foreignEditor.revision
        expectEventChanged(foreignEditor.replace(lateCopy, with: crossAccountEdit),
                           "logged-out edit was accepted")
        expect(foreignEditor.events.isEmpty && foreignEditor.revision == loggedOutRevision,
               "logged-out edit mutated memory or revision")

        let duplicate = event("Duplicate")
        var duplicateVariant = duplicate
        duplicateVariant.name = "Duplicate variant"
        try editor.restore([leading, duplicate, duplicateVariant, trailing])
        let duplicateRevision = editor.revision
        let duplicateEvents = editor.events
        var duplicateEdit = duplicate
        duplicateEdit.name = "Duplicate edit"
        expectEventChanged(editor.replace(duplicate, with: duplicateEdit), "duplicate ID was editable")
        expect(!editor.remove(id: duplicate.id), "duplicate ID allowed deleting multiple events")
        expect(editor.events == duplicateEvents && editor.revision == duplicateRevision,
               "duplicate ID mutated memory or revision")

        try editor.restore(settledEvents)
        expect(editor.remove(id: lateCopy.id), "could not remove edited event")
        expect(!editor.remove(id: lateCopy.id), "second removal claimed success")
        let removedEvents = editor.events
        let removedRevision = editor.revision
        expectEventChanged(editor.replace(lateCopy, with: crossAccountEdit), "deleted event was overwritten")
        expect(editor.events == removedEvents && editor.revision == removedRevision,
               "deleted event mutated memory or revision")

        let closed = PlannerEvent(id: "closed", name: "Closed", dateIso: "2026-12-01",
                                  startMinutes: 500, endMinutes: 550, kind: "course", deletable: true)
        try editor.restore([closed])
        let closedRevision = editor.revision
        var reopened = closed
        reopened.kind = "custom"
        expectEventChanged(editor.replace(closed, with: reopened), "non-custom stored event was overwritten")
        expect(!editor.remove(id: closed.id), "non-custom stored event was deleted")
        expect(editor.events == [closed] && editor.revision == closedRevision,
               "closed stored event mutated memory or revision")

        let failureRoot = root.appendingPathComponent("write-failure", isDirectory: true)
        try manager.createDirectory(at: failureRoot, withIntermediateDirectories: true)
        let failingStore = PlannerEventStore(root: failureRoot)
        failingStore.activate(account: "fixture-write-failure")
        let persisted = event("Persisted")
        expect(failingStore.add(persisted), "failure fixture seed add failed")
        let failureEvents = failingStore.events
        let failureRevision = failingStore.revision
        let plannerDirectory = failureRoot.appendingPathComponent("planner-v2", isDirectory: true)
        try manager.removeItem(at: plannerDirectory)
        try Data("not-a-directory".utf8).write(to: plannerDirectory)
        var unsavedEdit = persisted
        unsavedEdit.name = "Must not commit"
        expectStorageUnavailable(failingStore.replace(persisted, with: unsavedEdit),
                                 "real write failure did not return storageUnavailable")
        expect(!failingStore.remove(id: persisted.id), "failed removal claimed success")
        expect(failingStore.events == failureEvents && failingStore.revision == failureRevision,
               "write failure mutated memory or revision")

        let stillUnassigned = try Data(contentsOf: legacy)
        expect(stillUnassigned == bytes, "unassigned legacy file changed")
        print("Planner: A/B lifecycle, edit guards, restart and write-failure protection passed")
    }
}

import Foundation

// Mirrors the existing schedule fixture's single URL dependency, not a live service.
enum PortalClient { static let portalBase = "https://example.invalid/portal" }

@main struct PlannerPrivacyFixture {
    @MainActor static func main() throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: root) }
        func event(_ name: String) -> PlannerEvent {
            PlannerEvent(name: name, dateIso: "2026-12-01", startMinutes: 500, endMinutes: 550)
        }
        let legacy = root.appendingPathComponent("planner-events.json")
        let bytes = try JSONEncoder().encode([event("unassigned")])
        try bytes.write(to: legacy)
        let a = event("A"), b = event("B")
        let store = PlannerEventStore(root: root)
        store.activate(account: "fixture-A")
        precondition(store.isActive(for: "fixture-A") && store.events.isEmpty)
        store.add(a)
        store.activate(account: "fixture-B")
        precondition(!store.isActive(for: "fixture-A") && store.isActive(for: "fixture-B") && store.events.isEmpty)
        try store.restore([b])
        store.activate(account: nil)
        store.add(a)
        precondition(store.events.isEmpty && !store.isActive(for: "fixture-B"))
        do {
            try store.restore([a])
            preconditionFailure("Unauthenticated restore was accepted")
        } catch {}
        let afterRestart = PlannerEventStore(root: root)
        precondition(afterRestart.events.isEmpty)
        afterRestart.activate(account: "fixture-A")
        precondition(afterRestart.events == [a])
        afterRestart.activate(account: "fixture-B")
        precondition(afterRestart.events == [b])
        let stillUnassigned = try Data(contentsOf: legacy)
        precondition(stillUnassigned == bytes)
        print("Planner: synthetic A/B, logout, restart and unassigned legacy retention passed")
    }
}

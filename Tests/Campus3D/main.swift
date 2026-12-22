import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

func require(_ value: @autoclosure () -> Bool, _ detail: String) {
    guard value() else { fatalError(detail) }
}

let folder = URL(fileURLWithPath: CommandLine.arguments[1])
func data(_ name: String) throws -> Data {
    try Data(contentsOf: folder.appendingPathComponent(name + ".json"))
}

let catalog = try IndoorCatalog.load(data: data("PathlyCatalog"))
let entrances = try CampusEntranceCatalog.load(data: data("CampusEntrances"), catalog: catalog)
var located = Set<String>()
for campus in Campus.allCases {
    let mesh = try CampusMesh(data: data(campus == .nanhu ? "Campus3DNanhu" : "Campus3DHunnan"))
    let buildings = catalog.buildings.filter { $0.campus == (campus == .nanhu ? "main" : "south") }
    let owners = Set(mesh.blocks.flatMap { $0[0].owners })
    require(owners == Set(buildings.map(\.id)).subtracting(["CaiLiao"]), "match all available footprints")
    require(mesh.ground.first?.kind == .land && mesh.ground.contains { $0.kind == .path }, "campus and streets")
    require(mesh.blocks.contains { $0[0].kind == .library }, "landmark")
    if campus == .hunnan {
        require(mesh.blocks.contains { $0[0].owners == ["XinXi"] && $0[0].rings.count == 3 }, "preserve courtyards")
    }
    for base in mesh.blocks.map({ $0[0] }) where !base.owners.isEmpty {
        let available = entrances.entrances.filter { base.owners.contains($0.buildingID) }
        let choices = base.entranceChoices(in: entrances.entrances, selected: nil)
        require(choices.count == base.owners.count, "offer one entry for each building sharing this footprint")
        require(choices.map(\.buildingID) == base.owners, "do not silently route to the first co-owner")
        for door in available {
            let current = base.entranceChoices(in: entrances.entrances, selected: door.id)
            require(current.contains(door), "tapping a roof must preserve the selected gate " + door.id)
        }
        require(base.entranceChoices(in: [], selected: nil).isEmpty, "never invent a missing door")
    }
    for building in buildings {
        let gates = entrances.entrances.filter { $0.buildingID == building.id }
        let center = mesh.anchor(for: building.id, gates: gates, campus: campus)!
        require(mesh.bounds.contains(center), "building center within campus")
        for gate in gates {
            let p = CampusMesh.position(gate, campus: campus)
            require(mesh.bounds.contains(p) && hypot(p.x - center.x, p.y - center.y) < 145, "gate alignment " + gate.id)
            located.insert(gate.id)
        }
    }
}
require(located.count == 57, "every door has a model point")
let floor = try CampusMesh(data: data("Campus3DFloor"), floor: true)
require(floor.ground.map(\.kind) == [.plate, .frame] && floor.blocks.isEmpty, "separate reusable plate")
for invalid in ["[]", #"[{"kind":"land","bottom":3,"top":1,"owners":[],"rings":[[0,0,1,0,0,1]]}]"#,
                #"[{"kind":"land","bottom":0,"top":1,"owners":[],"rings":[[0,0,1,0,0]]}]"#] {
    require((try? CampusMesh(data: Data(invalid.utf8))) == nil, "reject broken geometry")
}

var camera = CampusCamera()
camera.angle = 0
let viewport = CGSize(width: 360, height: 410)
let point = CGPoint(x: 19, y: 4)
let first = camera.projection(size: viewport, span: 100)
require(first.screen(.zero).x == 180 && first.screen(.zero).y == 205, "center")
require(first.screen(point).x > 180 && first.screen(point).y < 205, "east and north")
require(first.screen(point, height: 20).y < first.screen(point).y, "height")
camera.rotate(by: .pi / 2, tilt: .pi)
let rotated = camera.projection(size: viewport, span: 100)
require(rotated.screen(point).x < 180 && rotated.screen(point).y < 205, "quarter turn")
require(camera.elevation < .pi / 2, "no inversion")
camera.resize(by: 500)
require(camera.zoom <= 12 && camera.zoom > 1, "maximum zoom")
camera.pan(by: CGSize(width: 20, height: -14), projection: rotated)
let panned = camera.projection(size: viewport, span: 100)
require(panned.screen(.zero).x > 180 && panned.screen(.zero).y < 205, "pan follows gesture")
camera.resize(by: 0)
require(camera.zoom >= 0.5, "no collapse")
camera = CampusCamera()
let restored = camera.projection(size: viewport, span: 100)
require(restored.screen(.zero) == first.screen(.zero), "reset")

let building = catalog.buildings.first { $0.id == "BuildingOne" }!
func plan(_ key: String) -> [String: Any] {
    let samples = building.maps[key]!.keys.compactMap(Int.init).sorted().prefix(4)
    return ["type":"PLAN", "picName":key, "points":Array(samples)]
}
let down: [String: Any] = ["type":"VERTICAL", "fromFloor":3, "toFloor":1, "elevator":true]
let up: [String: Any] = ["type":"VERTICAL", "fromFloor":1, "toFloor":2, "elevator":false]
let rows = [plan("BuildingOne-A3-S"), down, plan("BuildingOne-1-N"), up, plan("BuildingOne-2-E")]
let route = try IndoorRoute.parse(["code":200, "data":["steps": rows]], building: building)
let stack = IndoorRouteStack(route: route)
require(stack.plans.map(\.id) == [0, 2, 4] && stack.plans[0].points == route.steps[0].points, "preserve traversal and exact points")
require(stack.height(for: 0) > stack.height(for: 4) && stack.height(for: 4) > stack.height(for: 2), "descending and ascending levels")
require(stack.links.map(\.transition.elevator) == [true, false], "stairs and elevator")
require(stack.links.map(\.from.id) == [0, 2] && stack.links.map(\.to.id) == [2, 4], "connect correct plan endpoints")
let direct = IndoorRouteStack(route: IndoorRoute(steps: [route.steps[2]]))
require(direct.links.isEmpty && direct.height(for: 2) == 0, "single level")
let interrupted = IndoorRouteStack(route: IndoorRoute(steps: [route.steps[0], route.steps[2], route.steps[3]]))
require(interrupted.links.isEmpty, "never invent a transfer")
require(IndoorRouteStack.position(.init(x: 0, y: 100), aspect: 2) == CGPoint(x: -50, y: -25), "image alignment in landscape")
require(IndoorRouteStack.position(.init(x: 100, y: 0), aspect: 0.5) == CGPoint(x: 25, y: 50), "image alignment in portrait")
print("PASS 3D assets / 19 buildings / 57 gates / camera / ordered indoor transfers")

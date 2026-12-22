import Foundation

/// Vertical Sculta extrusions in metres, with counter-clockwise outlines and clockwise courtyards.
struct CampusMesh {
    enum Material: String, Decodable {
        case land, park, grove, pond, path, track, field, court, lot
        case hall, classroom, library, roof, rim, terrace
        case plate, frame
    }

    struct Solid {
        let kind: Material
        let owners: [String]
        let bottom: CGFloat
        let top: CGFloat
        let rings: [[CGPoint]]
        let bounds: CGRect

        var center: CGPoint { CampusMesh.center(of: bounds) }

        /// A roof can belong to more than one department. Only a door or a
        /// building label identifies a single destination in that case.
        func entranceChoices(in gates: [CampusEntrance], selected: String?) -> [CampusEntrance] {
            owners.compactMap { owner in
                if let selected, let active = gates.first(where: { $0.buildingID == owner && $0.id == selected }) {
                    return active
                }
                return gates.first { $0.buildingID == owner }
            }
        }
    }

    // Foundation provides scalar coordinates on all supported platforms. Keep
    // extent calculations independent of the CoreGraphics drawing extensions.
    private static func extent(of points: [CGPoint]) -> CGRect {
        let xs = points.map(\.x), ys = points.map(\.y)
        let x = xs.min() ?? 0, y = ys.min() ?? 0
        return CGRect(x: x, y: y, width: (xs.max() ?? x) - x, height: (ys.max() ?? y) - y)
    }

    private static func center(of box: CGRect) -> CGPoint {
        CGPoint(x: box.origin.x + box.size.width / 2, y: box.origin.y + box.size.height / 2)
    }

    private struct Record: Decodable {
        let kind: Material
        let owners: [String]
        let bottom: CGFloat
        let top: CGFloat
        let rings: [[CGFloat]]

        func solid() throws -> Solid {
            guard bottom < top, bottom >= -100, top < 200, !rings.isEmpty else { throw IndoorNavigationError.catalog }
            let loops: [[CGPoint]] = try rings.map { row in
                guard row.count >= 6, row.count.isMultiple(of: 2),
                      row.allSatisfy({ $0.isFinite && abs($0) < 1500 }) else { throw IndoorNavigationError.catalog }
                return stride(from: 0, to: row.endIndex, by: 2).map { (i: Int) -> CGPoint in
                    CGPoint(x: row[i], y: row[i + 1])
                }
            }
            let box = CampusMesh.extent(of: loops.flatMap { $0 })
            guard box.size.width > 0, box.size.height > 0 else { throw IndoorNavigationError.catalog }
            return Solid(kind: kind, owners: owners, bottom: bottom, top: top, rings: loops, bounds: box)
        }
    }

    let ground: [Solid]
    let blocks: [[Solid]]
    let bounds: CGRect

    init(data: Data, floor: Bool = false) throws {
        let records = try JSONDecoder().decode([Record].self, from: data)
        var terrain: [Solid] = []
        var groups: [[Solid]] = []
        for record in records {
            let part = try record.solid()
            switch part.kind {
            case .classroom, .hall, .library:
                groups.append([part])
            case .roof, .rim, .terrace:
                guard let base = groups.last?.last, part.owners == base.owners, part.bottom == base.top else {
                    throw IndoorNavigationError.catalog
                }
                groups[groups.count - 1].append(part)
            default:
                terrain.append(part)
            }
        }
        guard let first = terrain.first, first.kind == (floor ? .plate : .land) else { throw IndoorNavigationError.catalog }
        ground = terrain
        blocks = groups
        bounds = first.bounds
    }

    static func position(_ gate: CampusEntrance, campus: Campus) -> CGPoint {
        let latitude = campus == .nanhu ? 41.7632 : 41.65085
        let longitude = campus == .nanhu ? 123.412 : 123.41813
        return CGPoint(x: (gate.longitude - longitude) * 111320 * cos(latitude * .pi / 180),
                       y: (gate.latitude - latitude) * 111320)
    }

    func anchor(for building: String, gates: [CampusEntrance], campus: Campus) -> CGPoint? {
        let parts = blocks.compactMap(\.first).filter { $0.owners.contains(building) }
        if let part = parts.first, part.owners.count == 1 {
            if parts.count == 1 { return part.center }
            return Self.center(of: Self.extent(of: parts.flatMap { $0.rings[0] }))
        }
        // A shared footprint can have distinct doors. Where there is no footprint
        // (Materials), show only the recorded entrance, never a guessed building.
        let points = gates.filter { $0.buildingID == building }.map { Self.position($0, campus: campus) }
        guard !points.isEmpty else { return nil }
        return CGPoint(x: points.map(\.x).reduce(0, +) / CGFloat(points.count),
                       y: points.map(\.y).reduce(0, +) / CGFloat(points.count))
    }
}

struct CampusCamera {
    var angle: CGFloat = -0.24
    private(set) var elevation: CGFloat = 0.88
    private(set) var zoom: CGFloat = 1
    var target = CGPoint(x: 0, y: 0)

    mutating func rotate(by delta: CGFloat, tilt: CGFloat) {
        angle = (angle + delta).truncatingRemainder(dividingBy: 2 * .pi)
        elevation = min(1.48, max(0.32, elevation + tilt))
    }

    mutating func resize(by factor: CGFloat) {
        zoom = min(12, max(0.65, zoom * factor))
    }

    mutating func pan(by delta: CGSize, projection: Projection) {
        let dx = delta.width / projection.scale
        let dy = -delta.height / (projection.scale * projection.slope)
        target.x -= dx * projection.cosine + dy * projection.sine
        target.y -= dy * projection.cosine - dx * projection.sine
    }

    struct Projection {
        let origin: CGPoint
        let center: CGPoint
        let scale: CGFloat
        let cosine: CGFloat
        let sine: CGFloat
        let slope: CGFloat
        let rise: CGFloat

        func depth(_ p: CGPoint) -> CGFloat {
            (p.x - origin.x) * sine + (p.y - origin.y) * cosine
        }

        func screen(_ point: CGPoint, height: CGFloat = 0) -> CGPoint {
            let x = (point.x - origin.x) * cosine - (point.y - origin.y) * sine
            return CGPoint(x: center.x + x * scale, y: center.y - (depth(point) * slope + height * rise) * scale)
        }
    }

    func projection(size: CGSize, span: CGFloat, verticalSpan: CGFloat = 0) -> Projection {
        let scale = min(max(1, size.width) / max(1, span),
                        max(1, size.height) / max(1, span * sin(elevation) + verticalSpan * cos(elevation)))
        return Projection(origin: target, center: CGPoint(x: size.width / 2, y: size.height / 2),
                          scale: scale * zoom, cosine: cos(angle), sine: sin(angle),
                          slope: sin(elevation), rise: cos(elevation))
    }
}

struct IndoorRouteStack {
    struct Link {
        let from: IndoorRouteStep
        let transition: IndoorRouteStep
        let to: IndoorRouteStep
    }

    let plans: [IndoorRouteStep]
    let links: [Link]
    private let heights: [Int: CGFloat]
    var verticalSpan: CGFloat { CGFloat(max(0, plans.count - 1)) * 72 }

    init(route: IndoorRoute) {
        let steps = route.steps
        plans = steps.filter { !$0.isVertical }
        var changes: [Link] = []
        var levels: [Int: Double] = [:]
        for (index, step) in steps.enumerated() where step.isVertical && index > 0 && index + 1 < steps.count {
            let from = steps[index - 1], to = steps[index + 1]
            guard !from.isVertical, !to.isVertical else { continue }
            changes.append(Link(from: from, transition: step, to: to))
            levels[from.id] = step.fromFloor.flatMap(Double.init)
            levels[to.id] = step.toFloor.flatMap(Double.init)
        }
        links = changes
        // A wing or view direction may change between plans. Retain one plate per
        // image and keep the traversal order independent of the displayed elevation.
        let ordered = plans.sorted {
            let a = levels[$0.id] ?? 0, b = levels[$1.id] ?? 0
            return a == b ? $0.id < $1.id : a < b
        }
        var result: [Int: CGFloat] = [:]
        for (offset, plan) in ordered.enumerated() {
            result[plan.id] = (CGFloat(offset) - CGFloat(ordered.count - 1) / 2) * 72
        }
        heights = result
    }

    func height(for id: Int) -> CGFloat { heights[id] ?? 0 }

    static func position(_ point: IndoorCoordinate, aspect: CGFloat) -> CGPoint {
        CGPoint(x: (point.x - 50) * min(1, aspect), y: (50 - point.y) / max(1, aspect))
    }
}

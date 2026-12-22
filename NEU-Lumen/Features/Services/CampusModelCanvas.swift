import UIKit

/// Orthographic renderer for the bundled Sculta extrusions. Drawing and picking
/// share the same camera, including when the user rotates or changes elevation.
final class CampusModelCanvas: UIView, UIGestureRecognizerDelegate {
    enum Scene {
        case site(Campus, [CampusEntranceMapPlace], String?)
        case route(IndoorRouteStack, [Int: UIImage], Int?)
    }

    private let mesh: CampusMesh
    private var scene: Scene
    private var camera = CampusCamera()
    private var hits: [(path: CGPath, keys: [String])] = []
    private var focus: String?
    var select: (([String]) -> Void)?

    init(mesh: CampusMesh, scene: Scene) {
        self.mesh = mesh
        self.scene = scene
        super.init(frame: .zero)
        isOpaque = true
        clipsToBounds = true
        contentMode = .redraw
        layer.cornerRadius = 20
        layer.cornerCurve = .continuous
        backgroundColor = UIColor { traits in
            traits.userInterfaceStyle == .dark ? UIColor(red: 0.08, green: 0.14, blue: 0.20, alpha: 1)
                : UIColor(red: 0.90, green: 0.95, blue: 0.98, alpha: 1)
        }
        let pan = UIPanGestureRecognizer(target: self, action: #selector(drag(_:)))
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(Self.pinch(_:)))
        let turn = UIRotationGestureRecognizer(target: self, action: #selector(Self.turn(_:)))
        let tap = UITapGestureRecognizer(target: self, action: #selector(pick(_:)))
        for gesture in [pan, pinch, turn, tap] as [UIGestureRecognizer] {
            gesture.delegate = self
            addGestureRecognizer(gesture)
        }
        installControls()
        show(scene)
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (canvas: CampusModelCanvas, _) in
            canvas.setNeedsDisplay()
        }
    }

    required init?(coder: NSCoder) { nil }

    func show(_ scene: Scene) {
        self.scene = scene
        let key: String
        switch scene {
        case let .site(campus, _, selection):
            key = campus.rawValue + (selection ?? "")
        case let .route(_, _, id):
            key = "plan" + String(id ?? -1)
        }
        if key != focus { focus = key; reset() }
        setNeedsDisplay()
    }

    private func reset() {
        camera = CampusCamera()
        switch scene {
        case let .site(campus, entries, selection):
            camera.target = CGPoint(x: mesh.bounds.midX, y: mesh.bounds.midY)
            if let entry = entries.first(where: { $0.id == selection }) {
                camera.target = CampusMesh.position(entry.entrance, campus: campus)
                camera.resize(by: 3.4)
            }
        case let .route(stack, _, id):
            camera.angle = -0.12
            if id == nil && stack.plans.count > 1 { camera.rotate(by: 0, tilt: -0.32) }
        }
        setNeedsDisplay()
    }

    private var projection: CampusCamera.Projection {
        switch scene {
        case .site:
            let width = mesh.bounds.width, height = mesh.bounds.height
            let extent = max(width, height) * 1.19
            return camera.projection(size: bounds.size, span: extent, verticalSpan: 45)
        case let .route(stack, _, focused):
            return camera.projection(size: bounds.size, span: 143, verticalSpan: focused == nil ? stack.verticalSpan + 42 : 42)
        }
    }

    private func installControls() {
        let controls = UIStackView()
        controls.translatesAutoresizingMaskIntoConstraints = false
        controls.axis = .horizontal
        controls.backgroundColor = UIColor.secondarySystemGroupedBackground.withAlphaComponent(0.93)
        controls.layer.cornerRadius = 18
        func add(_ symbol: String, _ title: String, _ action: @escaping (CampusModelCanvas) -> Void) {
            var style = UIButton.Configuration.plain()
            style.image = UIImage(systemName: symbol)
            style.contentInsets = .zero
            let button = UIButton(configuration: style, primaryAction: UIAction { [weak self] _ in
                guard let self else { return }
                action(self)
                self.setNeedsDisplay()
            })
            button.accessibilityLabel = title
            button.widthAnchor.constraint(equalToConstant: 42).isActive = true
            controls.addArrangedSubview(button)
        }
        add("rotate.left", "向左旋转") { $0.camera.rotate(by: .pi / 6, tilt: 0) }
        add("rotate.right", "向右旋转") { $0.camera.rotate(by: -.pi / 6, tilt: 0) }
        add("minus", "缩小") { $0.camera.resize(by: 0.8) }
        add("plus", "放大") { $0.camera.resize(by: 1.25) }
        add("scope", "重置视角") { $0.reset() }
        addSubview(controls)
        NSLayoutConstraint.activate([
            controls.centerXAnchor.constraint(equalTo: centerXAnchor),
            controls.heightAnchor.constraint(equalToConstant: 44),
            controls.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8)
        ])
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        touch.view === self
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        gestureRecognizer.view === self && other.view === self
    }

    @objc private func drag(_ gesture: UIPanGestureRecognizer) {
        let movement = gesture.translation(in: self)
        gesture.setTranslation(.zero, in: self)
        if gesture.numberOfTouches >= 2 {
            let view = projection
            camera.pan(by: CGSize(width: movement.x, height: movement.y), projection: view)
        } else if gesture.numberOfTouches == 1 {
            camera.rotate(by: -movement.x * 0.009, tilt: movement.y * 0.006)
        }
        setNeedsDisplay()
    }

    @objc private func pinch(_ gesture: UIPinchGestureRecognizer) {
        camera.resize(by: gesture.scale)
        gesture.scale = 1
        setNeedsDisplay()
    }

    @objc private func turn(_ gesture: UIRotationGestureRecognizer) {
        camera.rotate(by: -gesture.rotation, tilt: 0)
        gesture.rotation = 0
        setNeedsDisplay()
    }

    @objc private func pick(_ gesture: UITapGestureRecognizer) {
        let point = gesture.location(in: self)
        if let hit = hits.last(where: { $0.path.contains(point, using: .evenOdd) }) {
            select?(hit.keys)
        }
    }

    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        backgroundColor?.setFill()
        context.fill(bounds)
        hits.removeAll(keepingCapacity: true)
        context.setLineJoin(.round)
        context.setLineCap(.round)
        let view = projection
        switch scene {
        case let .site(campus, entries, selected):
            drawCampus(campus, entries: entries, selected: selected, view: view, context: context)
        case let .route(stack, images, focused):
            drawRoute(stack, images: images, focused: focused, view: view, context: context)
        }
    }

    private func drawCampus(_ campus: Campus, entries: [CampusEntranceMapPlace], selected: String?,
                            view: CampusCamera.Projection, context: CGContext) {
        let active = entries.first { $0.id == selected }
        let entrances = entries.map(\.entrance)
        for part in mesh.ground { solid(part, view: view, context: context) }
        let blocks = mesh.blocks.sorted { view.depth($0[0].center) > view.depth($1[0].center) }
        for block in blocks {
            let base = block[0]
            let keys = base.entranceChoices(in: entrances, selected: selected).map(\.id)
            let highlighted = active.map { base.owners.contains($0.building.id) } ?? false
            let shade = outline(base, view: view, height: 0, aspect: 1)
            context.saveGState()
            context.translateBy(x: view.scale * 4, y: view.scale * 6)
            context.addPath(shade)
            context.setFillColor(UIColor.black.withAlphaComponent(0.10).cgColor)
            context.fillPath(using: .evenOdd)
            context.restoreGState()
            for part in block {
                solid(part, view: view, context: context, highlighted: highlighted, keys: keys)
            }
        }
        var occupied: [CGRect] = []
        if let active {
            let gates = entries.filter { $0.building.id == active.building.id }.sorted { $0.id == selected && $1.id != selected }
            for entry in gates {
                let point = view.screen(CampusMesh.position(entry.entrance, campus: campus), height: 3)
                let title = entry.building.room(entry.entrance.gateID)?.title ?? "楼门"
                let current = entry.id == selected
                marker(point, color: current ? .systemRed : .systemBlue, key: entry.id, context: context)
                if let rect = badge(title, near: point, color: current ? .systemRed : .systemBlue,
                                    avoiding: occupied, context: context) {
                    occupied.append(rect)
                    hits.append((CGPath(rect: rect, transform: nil), [entry.id]))
                }
            }
        }
        var seen = Set<String>()
        for entry in entries where seen.insert(entry.building.id).inserted {
            let id = entry.building.id
            guard id != active?.building.id,
                  let center = mesh.anchor(for: id, gates: entrances, campus: campus) else { continue }
            let point = view.screen(center, height: id == "CaiLiao" ? 3 : 27)
            if id == "CaiLiao" { marker(point, color: .systemBlue, key: entry.id, context: context) }
            if let rect = badge(entry.building.name, near: point, color: UIColor(red: 0.10, green: 0.28, blue: 0.44, alpha: 1),
                                avoiding: occupied, context: context) {
                occupied.append(rect)
                hits.append((CGPath(rect: rect, transform: nil), [entry.id]))
            }
        }
        let north = CGPoint(x: 30 - view.sine * 16, y: 32 - view.cosine * 16)
        stroke([CGPoint(x: 30, y: 32), north], color: .systemRed, width: 2.5, context: context)
        ("N" as NSString).draw(at: CGPoint(x: north.x - 4, y: north.y - 9),
                                withAttributes: [.font: UIFont.boldSystemFont(ofSize: 12), .foregroundColor: UIColor.label])
    }

    private func outline(_ part: CampusMesh.Solid, view: CampusCamera.Projection, height: CGFloat, aspect: CGFloat) -> CGPath {
        let result = CGMutablePath()
        for ring in part.rings {
            let points = ring.map { p in view.screen(fit(p, aspect: aspect), height: height) }
            result.move(to: points[0])
            for point in points.dropFirst() { result.addLine(to: point) }
            result.closeSubpath()
        }
        return result
    }

    private func fit(_ point: CGPoint, aspect: CGFloat) -> CGPoint {
        CGPoint(x: point.x * min(1, aspect), y: point.y / max(1, aspect))
    }

    private func solid(_ part: CampusMesh.Solid, view: CampusCamera.Projection, context: CGContext,
                       highlighted: Bool = false, keys: [String] = [], altitude: CGFloat = 0, aspect: CGFloat = 1) {
        let bottom = part.bottom + altitude, top = part.top + altitude
        let cap = outline(part, view: view, height: top, aspect: aspect)
        let box = cap.boundingBoxOfPath.insetBy(dx: -1, dy: -(top - bottom) * view.scale)
        guard bounds.intersects(box) else { return }
        let color = material(part.kind, highlighted: highlighted)
        if (top - bottom) * view.scale > 0.7 {
            for ring in part.rings {
                for index in ring.indices {
                    let a = fit(ring[index], aspect: aspect), b = fit(ring[(index + 1) % ring.count], aspect: aspect)
                    let u = view.screen(a, height: top), v = view.screen(b, height: top)
                    guard u.x < v.x else { continue }
                    let path = CGMutablePath()
                    path.addLines(between: [u, v, view.screen(b, height: bottom), view.screen(a, height: bottom)])
                    path.closeSubpath()
                    context.addPath(path)
                    context.setFillColor(color.cgColor)
                    context.fillPath()
                    let shade: CGFloat = v.y < u.y ? 0.26 : 0.15
                    context.addPath(path)
                    context.setFillColor(UIColor.black.withAlphaComponent(shade).cgColor)
                    context.fillPath()
                    if !keys.isEmpty { hits.append((path, keys)) }
                }
            }
        }
        context.addPath(cap)
        context.setFillColor(color.cgColor)
        context.fillPath(using: .evenOdd)
        if !keys.isEmpty {
            context.addPath(cap)
            context.setStrokeColor(UIColor.white.withAlphaComponent(0.88).cgColor)
            context.setLineWidth(highlighted ? 1.4 : 0.65)
            context.strokePath()
            hits.append((cap, keys))
        }
    }

    private func material(_ kind: CampusMesh.Material, highlighted: Bool) -> UIColor {
        let light = traitCollection.userInterfaceStyle != .dark
        let rgb: Int
        switch kind {
        case .land: rgb = light ? 0xDCE7D8 : 0x304C47
        case .park: rgb = light ? 0xB9D9BA : 0x32644E
        case .grove: rgb = light ? 0x9DCAB0 : 0x28705E
        case .pond: rgb = light ? 0x79C3D5 : 0x22788F
        case .path: rgb = light ? 0xFFFCF3 : 0x8B9CA3
        case .track: rgb = 0xD69079
        case .field: rgb = 0x6CBA99
        case .court: rgb = 0x77BABC
        case .lot: rgb = light ? 0xC3D2D4 : 0x536F77
        case .hall: rgb = light ? 0xD9C0AA : 0x977F70
        case .roof: rgb = light ? 0xFFF3DF : 0xB2A899
        case .library: rgb = 0xE59869
        case .classroom: rgb = highlighted ? 0xDD6638 : 0x4584B6
        case .rim: rgb = highlighted ? 0xFFE3A7 : 0xE3F5FF
        case .terrace: rgb = highlighted ? 0xFFAE4E : 0x83C4E6
        case .plate: rgb = 0xE1EFF8
        case .frame: rgb = 0x589FC5
        }
        return UIColor(red: CGFloat(rgb >> 16) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                       blue: CGFloat(rgb & 255) / 255, alpha: 1)
    }
}

private extension CampusModelCanvas {
    func drawRoute(_ stack: IndoorRouteStack, images: [Int: UIImage], focused: Int?,
                   view: CampusCamera.Projection, context: CGContext) {
        func height(_ plan: IndoorRouteStep) -> CGFloat {
            focused == nil ? stack.height(for: plan.id) : 0
        }
        func aspect(_ plan: IndoorRouteStep) -> CGFloat {
            guard let size = images[plan.id]?.size, size.height > 0 else { return 1 }
            return size.width / size.height
        }
        func position(_ point: IndoorCoordinate, on plan: IndoorRouteStep) -> CGPoint {
            view.screen(IndoorRouteStack.position(point, aspect: aspect(plan)), height: height(plan))
        }
        let plans = stack.plans.filter { focused == nil || $0.id == focused }
        for plan in plans.sorted(by: { height($0) < height($1) }) {
            for part in mesh.ground {
                solid(part, view: view, context: context, altitude: height(plan), aspect: aspect(plan))
            }
            if let image = images[plan.id] {
                // Map the original image corners and the route through the very same transform.
                let a = position(IndoorCoordinate(x: 0, y: 0), on: plan)
                let b = position(IndoorCoordinate(x: 100, y: 0), on: plan)
                let c = position(IndoorCoordinate(x: 0, y: 100), on: plan)
                let transform = CGAffineTransform(a: b.x - a.x, b: b.y - a.y, c: c.x - a.x, d: c.y - a.y, tx: a.x, ty: a.y)
                context.saveGState()
                context.concatenate(transform)
                image.draw(in: CGRect(x: 0, y: 0, width: 1, height: 1), blendMode: .normal, alpha: 0.87)
                context.restoreGState()
            }
        }
        var occupied: [CGRect] = []
        if focused == nil {
            for link in stack.links {
                guard let last = link.from.points.last, let first = link.to.points.first else { continue }
                let a = position(last, on: link.from), b = position(first, on: link.to)
                let color: UIColor = link.transition.elevator ? .systemPurple : .systemOrange
                stroke([a, b], color: .white, width: 5, context: context)
                context.saveGState()
                context.setLineDash(phase: 0, lengths: [5, 4])
                stroke([a, b], color: color, width: 3, context: context)
                context.restoreGState()
                let mid = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
                let text = link.transition.elevator ? "电梯" : "楼梯"
                if let label = badge(text, near: mid, color: color, avoiding: occupied, context: context) {
                    occupied.append(label)
                }
            }
        }
        for plan in plans {
            let points = plan.points.map { position($0, on: plan) }
            guard let start = points.first, let end = points.last else { continue }
            stroke(points, color: .white, width: 7, context: context)
            stroke(points, color: .systemBlue, width: 4, context: context)
            let first = plan.id == stack.plans.first?.id, last = plan.id == stack.plans.last?.id
            marker(start, color: first ? .systemGreen : .systemBlue, key: nil, context: context)
            marker(end, color: last ? .systemRed : .systemBlue, key: nil, context: context)
            if first, let rect = badge("起", near: start, color: .systemGreen, avoiding: occupied, context: context) {
                occupied.append(rect)
            }
            if last, let rect = badge("终", near: end, color: .systemRed, avoiding: occupied, context: context) {
                occupied.append(rect)
            }
            let anchor = position(IndoorCoordinate(x: 5, y: 8), on: plan)
            let title = "\(plan.id + 1) · " + plan.title
            if let rect = badge(title, near: anchor, color: .systemIndigo, avoiding: occupied, context: context) {
                occupied.append(rect)
                hits.append((CGPath(rect: rect, transform: nil), [String(plan.id)]))
            }
        }
    }

    func stroke(_ points: [CGPoint], color: UIColor, width: CGFloat, context: CGContext) {
        guard points.count > 1 else { return }
        context.setLineWidth(width)
        context.setStrokeColor(color.cgColor)
        context.addLines(between: points)
        context.strokePath()
    }

    func marker(_ point: CGPoint, color: UIColor, key: String?, context: CGContext) {
        let rect = CGRect(x: point.x - 6, y: point.y - 6, width: 12, height: 12)
        context.setFillColor(color.cgColor)
        context.fillEllipse(in: rect)
        context.setStrokeColor(UIColor.white.cgColor)
        context.setLineWidth(2)
        context.strokeEllipse(in: rect)
        if let key { hits.append((CGPath(ellipseIn: rect.insetBy(dx: -8, dy: -8), transform: nil), [key])) }
    }

    func badge(_ title: String, near point: CGPoint, color: UIColor, avoiding occupied: [CGRect],
               context: CGContext) -> CGRect? {
        guard bounds.insetBy(dx: -4, dy: -4).contains(point), bounds.width > 80 else { return nil }
        let style: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 12, weight: .semibold),
                                                    .foregroundColor: UIColor.white]
        let size = (title as NSString).size(withAttributes: style)
        let width = ceil(size.width) + 12
        let x = min(bounds.width - width - 4, max(4, point.x - width / 2))
        for dy: CGFloat in [-34, 9, -59, 34] {
            let rect = CGRect(x: x, y: point.y + dy, width: width, height: 22)
            guard rect.minY > 3, rect.maxY < bounds.height - 54,
                  !occupied.contains(where: { $0.insetBy(dx: -2, dy: -2).intersects(rect) }) else { continue }
            stroke([point, CGPoint(x: rect.midX, y: rect.midY)], color: color, width: 1.2, context: context)
            context.addPath(CGPath(roundedRect: rect, cornerWidth: 8, cornerHeight: 8, transform: nil))
            context.setFillColor(color.cgColor)
            context.fillPath()
            (title as NSString).draw(at: CGPoint(x: rect.minX + 6, y: rect.midY - size.height / 2), withAttributes: style)
            return rect.insetBy(dx: -2, dy: -2)
        }
        return nil
    }
}

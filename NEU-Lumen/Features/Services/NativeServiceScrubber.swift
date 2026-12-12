import SwiftUI
import UIKit

struct NativeServiceScrubber: UIViewRepresentable {
    @Binding var selected: NativeCampusService
    @Binding var preview: NativeCampusService?
    let openSwitcher: () -> Void

    func makeUIView(context: Context) -> NativeServiceScrubberControl { NativeServiceScrubberControl() }

    func updateUIView(_ control: NativeServiceScrubberControl, context: Context) {
        control.onOpen = openSwitcher
        control.onPreview = { preview = $0 }
        control.onSelect = { selected = $0 }
        control.updateSelection(selected)
    }
}

final class NativeServiceScrubberControl: UIControl {
    private static let services = NativeCampusService.allCases
    private static let segmentGap: CGFloat = 2
    private let title = UILabel()
    private let symbol = UIImageView()
    private let chevron = UIImageView()
    private let segments = NativeServiceScrubberControl.services.map { _ in UIView() }
    private var selectedIndex = 0
    private var previewIndex: Int?
    private var startX: CGFloat?
    private var hasDragged = false
    private var visibleIndex: Int { previewIndex ?? selectedIndex }
    private var selectionFeedback: UISelectionFeedbackGenerator?

    var onOpen: (() -> Void)?
    var onPreview: ((NativeCampusService?) -> Void)?
    var onSelect: ((NativeCampusService) -> Void)?

    init() {
        super.init(frame: .zero)
        title.font = .preferredFont(forTextStyle: .headline)
        title.adjustsFontForContentSizeCategory = true
        title.textColor = .label
        title.isAccessibilityElement = false
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (control: NativeServiceScrubberControl, _) in
            control.setNeedsLayout()
        }
        symbol.contentMode = .scaleAspectFit
        symbol.tintColor = .label
        symbol.isAccessibilityElement = false
        chevron.image = UIImage(systemName: "chevron.down", withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .bold))
        chevron.contentMode = .scaleAspectFit
        chevron.tintColor = .secondaryLabel
        chevron.isAccessibilityElement = false
        chevron.isUserInteractionEnabled = false
        addSubview(title)
        addSubview(symbol)
        addSubview(chevron)
        for segment in segments {
            segment.isUserInteractionEnabled = false
            segment.layer.cornerRadius = 1.5
            addSubview(segment)
        }
        let hold = UILongPressGestureRecognizer(target: self, action: #selector(handleHold))
        hold.minimumPressDuration = 0.3
        let tap = UITapGestureRecognizer(target: self, action: #selector(openPicker))
        tap.require(toFail: hold)
        addGestureRecognizer(hold)
        addGestureRecognizer(tap)
        selectionFeedback = .campusSelection(in: self)
        isAccessibilityElement = true
        accessibilityIdentifier = "services.scrubber"
        accessibilityLabel = "原生服务切换"
        accessibilityTraits = [.button, .adjustable]
        accessibilityHint = "点按打开服务面板，也可调整当前服务"
        render(animated: false)
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        let direction = effectiveUserInterfaceLayoutDirection
        let gap = Self.segmentGap
        let segmentWidth = max(0, (bounds.width - CGFloat(segments.count - 1) * gap) / CGFloat(segments.count))
        let trackY = bounds.midY + 11
        for (index, segment) in segments.enumerated() {
            let column = direction == .rightToLeft ? segments.count - index - 1 : index
            segment.bounds.size = CGSize(width: segmentWidth, height: 3)
            segment.center = CGPoint(x: (segmentWidth + gap) * CGFloat(column) + segmentWidth / 2, y: trackY)
        }
        let height = max(0, trackY - 5)
        let chevronWidth: CGFloat = 12
        let spacing: CGFloat = 5
        let symbolWidth: CGFloat = 24
        chevron.isHidden = bounds.width < symbolWidth + spacing + chevronWidth
        let availableWidth = bounds.width - (chevron.isHidden ? 0 : spacing + chevronWidth)
        let size = title.sizeThatFits(CGSize(width: .greatestFiniteMagnitude, height: height))
        title.isHidden = size.width > availableWidth || size.height > height
        symbol.isHidden = !title.isHidden
        let width = min(availableWidth, title.isHidden ? symbolWidth : ceil(size.width))
        let rtl = direction == .rightToLeft
        title.frame = CGRect(x: rtl ? bounds.width - width : 0, y: 0, width: width, height: height)
        symbol.frame = title.frame
        let chevronX = rtl ? title.frame.minX - spacing - chevronWidth : title.frame.maxX + spacing
        chevron.frame = CGRect(x: chevronX, y: 0, width: chevronWidth, height: height)
    }

    func updateSelection(_ service: NativeCampusService) {
        guard let index = Self.services.firstIndex(of: service), index != selectedIndex else { return }
        selectedIndex = index
        render()
    }

    @objc private func openPicker() {
        guard isEnabled else { return }
        onOpen?()
    }

    @objc private func handleHold(_ gesture: UILongPressGestureRecognizer) {
        guard isEnabled else { clearPreview(); return }
        let x = gesture.location(in: self).x
        switch gesture.state {
        case .began:
            startX = x
            hasDragged = false
            selectionFeedback?.prepare()
            previewIndex = selectedIndex
            onPreview?(Self.services[selectedIndex])
            render()
        case .changed:
            guard let startX, hasDragged || abs(x - startX) >= 5 else { return }
            hasDragged = true
            let index = index(at: x)
            guard previewIndex != index else { return }
            previewIndex = index
            selectionFeedback?.selectionChanged()
            selectionFeedback?.prepare()
            onPreview?(Self.services[index])
            render()
        case .ended:
            if hasDragged { commit(index(at: x)) }
            clearPreview()
        case .cancelled, .failed:
            clearPreview()
        default: break
        }
    }

    func index(at x: CGFloat) -> Int {
        let position = effectiveUserInterfaceLayoutDirection == .rightToLeft ? bounds.width - x : x
        return NativeServicePosition.index(at: Double(position), width: Double(bounds.width), count: Self.services.count)
    }

    private func clearPreview() {
        guard previewIndex != nil else { return }
        previewIndex = nil
        startX = nil
        hasDragged = false
        onPreview?(nil)
        render()
    }

    private func commit(_ index: Int) {
        guard isEnabled, Self.services.indices.contains(index), index != selectedIndex else { return }
        selectedIndex = index
        if previewIndex != index { selectionFeedback?.selectionChanged() }
        onSelect?(Self.services[index])
        render()
    }

    private func render(animated: Bool = true) {
        let index = visibleIndex
        let current = Self.services[index]
        if title.text != current.title {
            title.text = current.title
            symbol.image = UIImage(systemName: current.symbol, withConfiguration: UIImage.SymbolConfiguration(textStyle: .headline))
            setNeedsLayout()
        }
        accessibilityValue = "\(current.title)，\(index + 1)/\(Self.services.count)"
        let reduceMotion = UIAccessibility.isReduceMotionEnabled
        let changes = {
            for (slot, segment) in self.segments.enumerated() {
                let distance = abs(slot - index)
                let lift = self.previewIndex != nil && !reduceMotion ? CGFloat(max(0, 3 - distance)) : 0
                segment.backgroundColor = UIColor.systemBlue.withAlphaComponent(distance == 0 ? 1 : 0.18 + lift * 0.09)
                segment.transform = CGAffineTransform(translationX: 0, y: -lift)
                    .scaledBy(x: 1, y: (distance == 0 ? 4.0 / 3 : 1) + lift * 0.48)
            }
        }
        if animated && !reduceMotion {
            UIView.animate(withDuration: 0.24, delay: 0, usingSpringWithDamping: 0.75, initialSpringVelocity: 0,
                           options: [.beginFromCurrentState, .allowUserInteraction], animations: changes)
        } else {
            UIView.performWithoutAnimation(changes)
        }
    }

    override func accessibilityActivate() -> Bool {
        guard isEnabled else { return false }
        openPicker()
        return true
    }

    override func accessibilityIncrement() { commit(selectedIndex + 1) }
    override func accessibilityDecrement() { commit(selectedIndex - 1) }
}

import SwiftUI
import UIKit

/// 设计常量：东大蓝主题、多字重排版系统、课程色板、通用格式化。
enum AppTheme {
    static let sectionCardRadius: CGFloat = 18
    static let sectionCardInset: CGFloat = 16

    @MainActor static func styleSectionCard(_ card: UIView) {
        card.backgroundColor = .secondarySystemGroupedBackground
        card.layer.cornerRadius = sectionCardRadius
        card.layer.cornerCurve = .continuous
    }

    @MainActor static func serviceHeader(_ content: UIView, horizontalInset: CGFloat = sectionCardInset) -> UIView {
        styleSectionCard(content)
        let inset = UIStackView(arrangedSubviews: [content])
        inset.axis = .vertical
        inset.isLayoutMarginsRelativeArrangement = true
        inset.directionalLayoutMargins = .init(top: 8, leading: horizontalInset, bottom: 8, trailing: horizontalInset)
        return inset
    }

    @MainActor static func styleSectionRow(_ cell: UITableViewCell, in table: UITableView, at index: IndexPath) {
        var corners: CACornerMask = []
        if index.row == 0 { corners.formUnion([.layerMinXMinYCorner, .layerMaxXMinYCorner]) }
        if index.row + 1 == table.numberOfRows(inSection: index.section) {
            corners.formUnion([.layerMinXMaxYCorner, .layerMaxXMaxYCorner])
        }
        cell.layer.cornerCurve = .continuous
        cell.layer.maskedCorners = corners
        cell.layer.cornerRadius = sectionCardRadius
        cell.clipsToBounds = true
    }

    static func actionButton(prominent: Bool = true) -> UIButton.Configuration {
        if #available(iOS 26.0, *) {
            return prominent ? .prominentGlass() : .glass()
        }
        return prominent ? .filled() : .tinted()
    }

    /// 门户 site/info 返回的主题色 #3553A2。
    static let tintColor = UIColor(red: 0x35 / 255.0, green: 0x53 / 255.0, blue: 0xA2 / 255.0, alpha: 1)
    /// 深色渐变底色 #1F2C60。
    static let accentDeepColor = UIColor(red: 0x1F / 255.0, green: 0x2C / 255.0, blue: 0x60 / 255.0, alpha: 1)
    /// 适配深浅色对比度的交互主题色。
    static let interactiveTint = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.59, green: 0.70, blue: 0.96, alpha: 1)
            : tintColor
    }
    static let accent = Color(uiColor: tintColor)
    /// 深色模式品牌底 #1F2C60。
    static let accentDeep = Color(red: 0x1F / 255.0, green: 0x2C / 255.0, blue: 0x60 / 255.0)

    /// 支持精确字重、圆体数字与动态字号缩放（单次缩放）的 UIKit 字体构造器。
    static func font(
        _ style: UIFont.TextStyle,
        weight: UIFont.Weight = .regular,
        design: UIFontDescriptor.SystemDesign = .default,
        monospacedDigits: Bool = false
    ) -> UIFont {
        let baseTraits = UITraitCollection(preferredContentSizeCategory: .large)
        let baseSize = UIFont.preferredFont(forTextStyle: style, compatibleWith: baseTraits).pointSize
        return font(size: baseSize, relativeTo: style, weight: weight, design: design, monospacedDigits: monospacedDigits)
    }

    static func font(
        size: CGFloat,
        relativeTo style: UIFont.TextStyle,
        weight: UIFont.Weight = .regular,
        design: UIFontDescriptor.SystemDesign = .default,
        monospacedDigits: Bool = false
    ) -> UIFont {
        let base: UIFont
        if monospacedDigits && design == .default {
            base = .monospacedDigitSystemFont(ofSize: size, weight: weight)
        } else {
            let system = UIFont.systemFont(ofSize: size, weight: weight)
            if var descriptor = system.fontDescriptor.withDesign(design) {
                if monospacedDigits {
                    descriptor = descriptor.addingAttributes([
                        .featureSettings: [[
                            UIFontDescriptor.FeatureKey.type: kNumberSpacingType,
                            UIFontDescriptor.FeatureKey.selector: kMonospacedNumbersSelector
                        ]]
                    ])
                }
                base = UIFont(descriptor: descriptor, size: size)
            } else {
                base = system
            }
        }
        return UIFontMetrics(forTextStyle: style).scaledFont(for: base)
    }

    /// 课程块基础色板（UIKit / SwiftUI 共用，配合浅底深字与侧边色条保持深浅色高可读性）。
    static let courseUIColors: [UIColor] = [
        UIColor(red: 0x35 / 255.0, green: 0x53 / 255.0, blue: 0xA2 / 255.0, alpha: 1),
        UIColor(red: 0x0E / 255.0, green: 0x7C / 255.0, blue: 0x7A / 255.0, alpha: 1),
        UIColor(red: 0xB4 / 255.0, green: 0x59 / 255.0, blue: 0x16 / 255.0, alpha: 1),
        UIColor(red: 0x7A / 255.0, green: 0x3E / 255.0, blue: 0x9D / 255.0, alpha: 1),
        UIColor(red: 0x1D / 255.0, green: 0x6F / 255.0, blue: 0xB2 / 255.0, alpha: 1),
        UIColor(red: 0xB0 / 255.0, green: 0x2E / 255.0, blue: 0x5C / 255.0, alpha: 1),
        UIColor(red: 0x4E / 255.0, green: 0x6E / 255.0, blue: 0x28 / 255.0, alpha: 1),
    ]

    static let coursePalette: [Color] = courseUIColors.map { Color(uiColor: $0) }

    /// 课程名稳定哈希 → UIKit 色板颜色（FNV-1a）。
    static func courseUIColor(for name: String) -> UIColor {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in name.utf8 {
            hash = (hash ^ UInt64(byte)) &* 0x100000001b3
        }
        return courseUIColors[Int(hash % UInt64(courseUIColors.count))]
    }

    /// 课程名稳定哈希 → 色板索引（FNV-1a）。
    static func courseColor(for name: String) -> Color {
        Color(uiColor: courseUIColor(for: name))
    }

    /// 课程块柔和底色（与卡片底色实色混合，避免跨大节课程块透出底层网格缝隙，兼容深浅色与高对比度）。
    static func courseSurface(for base: UIColor, traits: UITraitCollection) -> UIColor {
        let dark = traits.userInterfaceStyle == .dark
        let highContrast = traits.accessibilityContrast == .high
        let resolved = base.resolvedColor(with: traits)
        let canvas = UIColor.secondarySystemGroupedBackground.resolvedColor(with: traits)
        let weight: CGFloat = dark ? (highContrast ? 0.36 : 0.25) : (highContrast ? 0.20 : 0.13)
        var r1: CGFloat = 0, g1: CGFloat = 0, b1: CGFloat = 0, a1: CGFloat = 0
        var r2: CGFloat = 0, g2: CGFloat = 0, b2: CGFloat = 0, a2: CGFloat = 0
        guard resolved.getRed(&r1, green: &g1, blue: &b1, alpha: &a1),
              canvas.getRed(&r2, green: &g2, blue: &b2, alpha: &a2) else {
            return resolved.withAlphaComponent(weight)
        }
        return UIColor(
            red: r1 * weight + r2 * (1 - weight),
            green: g1 * weight + g2 * (1 - weight),
            blue: b1 * weight + b2 * (1 - weight),
            alpha: 1
        )
    }

    /// 课程块高可读文字色（浅色沉稳加深，深色柔和提亮）。
    static func courseInk(for base: UIColor, traits: UITraitCollection) -> UIColor {
        let resolved = base.resolvedColor(with: traits)
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        guard resolved.getHue(&h, saturation: &s, brightness: &b, alpha: &a) else {
            return traits.userInterfaceStyle == .dark ? .white : resolved
        }
        if traits.userInterfaceStyle == .dark {
            return UIColor(hue: h, saturation: max(0.18, s * 0.45), brightness: min(0.98, max(0.88, b + 0.35)), alpha: 1)
        }
        return UIColor(hue: h, saturation: min(1, s * 1.08), brightness: max(0.24, b * 0.68), alpha: 1)
    }

    /// 首页品牌头卡斜向柔和底纹色板。
    static func brandCardColors(for traits: UITraitCollection) -> [CGColor] {
        if traits.userInterfaceStyle == .dark {
            return [
                UIColor(red: 0.11, green: 0.15, blue: 0.25, alpha: 1).cgColor,
                UIColor(red: 0.08, green: 0.10, blue: 0.17, alpha: 1).cgColor
            ]
        }
        return [
            UIColor.white.cgColor,
            UIColor(red: 0.93, green: 0.955, blue: 0.995, alpha: 1).cgColor
        ]
    }

    /// 原生服务卡片的克制分组点缀色（以东大蓝为主轴，按场景轻度区分冷暖）。
    static func serviceTint(for service: NativeCampusService, traits: UITraitCollection) -> UIColor {
        let dark = traits.userInterfaceStyle == .dark
        switch service {
        case .academic, .analysis:
            return interactiveTint.resolvedColor(with: traits)
        case .payment:
            return dark ? UIColor(red: 0.94, green: 0.72, blue: 0.36, alpha: 1)
                        : UIColor(red: 0.76, green: 0.48, blue: 0.08, alpha: 1)
        case .affairs, .agenda:
            return dark ? UIColor(red: 0.52, green: 0.73, blue: 0.96, alpha: 1)
                        : UIColor(red: 0.15, green: 0.45, blue: 0.76, alpha: 1)
        case .mail, .news:
            return dark ? UIColor(red: 0.66, green: 0.62, blue: 0.96, alpha: 1)
                        : UIColor(red: 0.37, green: 0.34, blue: 0.72, alpha: 1)
        case .map, .library:
            return dark ? UIColor(red: 0.42, green: 0.80, blue: 0.76, alpha: 1)
                        : UIColor(red: 0.08, green: 0.50, blue: 0.49, alpha: 1)
        case .vpn, .telephone, .downloads:
            return dark ? UIColor(red: 0.58, green: 0.72, blue: 0.88, alpha: 1)
                        : UIColor(red: 0.23, green: 0.40, blue: 0.62, alpha: 1)
        }
    }

    static func greeting(_ date: Date = Date()) -> String {
        let hour = Calendar.current.component(.hour, from: date)
        switch hour {
        case 5..<9: return "早上好"
        case 9..<12: return "上午好"
        case 12..<14: return "中午好"
        case 14..<18: return "下午好"
        default: return "晚上好"
        }
    }

    static func daylightSymbol(at date: Date = Date()) -> String {
        (5..<18).contains(Calendar.current.component(.hour, from: date)) ? "sun.max.fill" : "moon.stars.fill"
    }
}

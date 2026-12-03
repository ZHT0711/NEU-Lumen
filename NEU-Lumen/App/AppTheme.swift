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

    /// 课程块色板（浅色底，深浅色模式均可读）。
    static let coursePalette: [Color] = [
        Color(red: 0x35 / 255, green: 0x53 / 255, blue: 0xA2 / 255),
        Color(red: 0x0E / 255, green: 0x7C / 255, blue: 0x7A / 255),
        Color(red: 0xB4 / 255, green: 0x59 / 255, blue: 0x16 / 255),
        Color(red: 0x7A / 255, green: 0x3E / 255, blue: 0x9D / 255),
        Color(red: 0x1D / 255, green: 0x6F / 255, blue: 0xB2 / 255),
        Color(red: 0xB0 / 255, green: 0x2E / 255, blue: 0x5C / 255),
        Color(red: 0x4E / 255, green: 0x6E / 255, blue: 0x28 / 255),
    ]

    /// 课程名稳定哈希 → 色板索引（FNV-1a）。
    static func courseColor(for name: String) -> Color {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in name.utf8 {
            hash = (hash ^ UInt64(byte)) &* 0x100000001b3
        }
        return coursePalette[Int(hash % UInt64(coursePalette.count))]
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

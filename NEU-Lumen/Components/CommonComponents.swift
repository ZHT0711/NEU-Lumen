import SwiftUI

extension PrimitiveButtonStyle where Self == LumenPressStyle {
    static var lumenPress: Self { Self() }
}

struct LumenPressStyle: PrimitiveButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        LumenPressButton(configuration: configuration)
    }
}

private struct LumenPressButton: View {
    let configuration: PrimitiveButtonStyleConfiguration
    @State private var activations = 0

    var body: some View {
        Button(role: configuration.role) {
            activations &+= 1
            configuration.trigger()
        } label: { configuration.label }
        .buttonStyle(LumenPressAppearance())
        .sensoryFeedback(.impact(weight: .light, intensity: 0.48), trigger: activations)
    }
}

private struct LumenPressAppearance: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.83 : 1)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.985 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: configuration.isPressed)
    }
}

/// 液态玻璃卡片：iOS 26+ 使用系统 glassEffect，低版本回退 ultraThinMaterial。
struct GlassCard<Content: View>: View {
    var cornerRadius: CGFloat = 20
    @ViewBuilder var content: () -> Content

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if #available(iOS 26.0, *) {
            content()
                .glassEffect(.regular, in: shape)
        } else {
            content()
                .background(.ultraThinMaterial, in: shape)
                .overlay(shape.strokeBorder(Color.primary.opacity(0.06)))
        }
    }
}

/// 错误态 + 重试。
struct ErrorStateView: View {
    let message: String
    var retryTitle: String = "重试"
    var onRetry: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "wifi.exclamationmark")
                .font(.system(size: 36))
                .foregroundStyle(.secondary)
            Text(message)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button(retryTitle, action: onRetry)
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 32)
        .padding(.horizontal, 24)
    }
}

/// 加载态。
struct LoadingView: View {
    var text: String = "加载中…"

    var body: some View {
        HStack(spacing: 12) {
            ProgressView().tint(Color(uiColor: AppTheme.interactiveTint))
            Text(text)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .accessibilityElement(children: .combine)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.vertical, 40)
    }
}

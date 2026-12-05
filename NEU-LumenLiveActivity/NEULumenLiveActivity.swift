import ActivityKit
import SwiftUI
import WidgetKit

struct NEULumenLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: NEULumenActivityAttributes.self) { context in
            let isStale = context.isStale || context.state.isExpired(at: .now)
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label("NEU-Lumen", systemImage: context.state.symbol)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    if isStale && !context.state.isScheduledCountdown {
                        Text(context.state.stalePrompt).font(.caption).foregroundStyle(.secondary)
                    }
                }
                HStack(alignment: .center, spacing: 14) {
                    ActivityDetails(state: context.state, isStale: isStale)
                    Spacer(minLength: 0)
                    ActivityValue(state: context.state, isStale: isStale)
                }
                if !isStale {
                    ActivityLockScreenProgress(state: context.state)
                }
            }
            .padding(16)
            .activityBackgroundTint(activityAccent(context.state.accent).opacity(0.12))
            .activitySystemActionForegroundColor(activityAccent(context.state.accent))
            .widgetURL(context.state.destination)
        } dynamicIsland: { context in
            let isStale = context.isStale || context.state.isExpired(at: .now)
            return DynamicIsland {
                // Only short, single-line content belongs beside the camera.
                // The title, countdown label AND timer live below it, full-width.
                DynamicIslandExpandedRegion(.leading) {
                    Image(systemName: context.state.symbol)
                        .font(.system(size: 16))
                        .foregroundStyle(activityAccent(context.state.accent))
                        .accessibilityHidden(true)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text(isStale && !context.state.isScheduledCountdown ? "待更新" : context.state.sourceTitle)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .padding(.trailing, 8)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    LiveActivityExpandedContent(state: context.state, isStale: isStale)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            } compactLeading: {
                Image(systemName: context.state.symbol)
                    .foregroundStyle(activityAccent(context.state.accent))
                    .accessibilityLabel(context.state.sourceTitle)
            } compactTrailing: {
                ActivityCompactValue(state: context.state, isStale: isStale)
                    .whenDynamicIslandFits()
            } minimal: {
                Image(systemName: isStale && !context.state.isScheduledCountdown ? "arrow.clockwise" : context.state.symbol)
                    .foregroundStyle(activityAccent(context.state.accent))
                    .accessibilityLabel(isStale && !context.state.isScheduledCountdown ? "内容待更新" : context.state.sourceTitle)
            }
            .widgetURL(context.state.destination)
            .keylineTint(activityAccent(context.state.accent))
        }
    }
}

private struct ActivityCompactValue: View {
    let state: NEULumenActivityAttributes.ContentState
    let isStale: Bool

    var body: some View {
        let now = Date()
        if state.isScheduledCountdown, isStale || (state.countdownDate ?? .distantPast) <= now {
            Image(systemName: "checkmark").accessibilityLabel("已到\(state.sourceTitle)时间")
        } else if isStale {
            Image(systemName: "arrow.clockwise").accessibilityLabel("内容待更新")
        } else if let target = state.countdownDate {
            if target > now {
                Text(timerInterval: now...target, countsDown: true)
                    .font(.caption2.monospacedDigit())
                    .lineLimit(1)
                    .multilineTextAlignment(.trailing)
                    .minimumScaleFactor(0.65)
                    .frame(width: 64)
            } else {
                Text("待更新").font(.caption2)
            }
        } else {
            Text(state.value.isEmpty ? String(state.title.prefix(2)) : state.value)
                .font(.caption2.monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(maxWidth: 64)
        }
    }
}

private extension View {
    @ViewBuilder
    func whenDynamicIslandFits() -> some View {
        #if compiler(>=6.4)
        if #available(iOS 27.0, *) {
            modifier(CompactActivityWidth())
        } else {
            self
        }
        #else
        self
        #endif
    }
}

#if compiler(>=6.4)
@available(iOS 27.0, *)
private struct CompactActivityWidth: ViewModifier {
    @Environment(\.isDynamicIslandLimitedInWidth) private var limitedWidth

    func body(content: Content) -> some View {
        if !limitedWidth { content }
    }
}
#endif

private struct ActivityDetails: View {
    let state: NEULumenActivityAttributes.ContentState
    let isStale: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            LiveActivitySymbolText(text: state.displayTitle(isStale: isStale), accent: state.accent).font(.headline).lineLimit(2)
            if let subtitle = state.displaySubtitle(isStale: isStale) {
                LiveActivitySymbolText(text: subtitle, accent: state.accent).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
            }
            if let secondary = state.displaySecondary(isStale: isStale) {
                Text(secondary).font(.caption.weight(.medium)).foregroundStyle(activityAccent(state.accent)).lineLimit(2)
            }
            if !isStale, let start = state.startDate, let end = state.endDate {
                HStack(spacing: 3) {
                    Text(start, style: .time)
                    Text("–")
                    Text(end, style: .time)
                }
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            }
        }
    }
}

private struct ActivityValue: View {
    let state: NEULumenActivityAttributes.ContentState
    let isStale: Bool

    private var target: Date? { state.countdownDate }

    var body: some View {
        let now = Date()
        if let target, !isStale, target > now {
            VStack(alignment: .trailing, spacing: 3) {
                Text(state.countdownTitle ?? "倒计时").font(.caption2).foregroundStyle(.secondary)
                    .lineLimit(1).minimumScaleFactor(0.8)
                Text(timerInterval: now...target, countsDown: true)
                    .font(.headline.monospacedDigit())
                    .lineLimit(1)
                    .multilineTextAlignment(.trailing)
                    .minimumScaleFactor(0.7)
                    .frame(width: 96)
            }
        } else if !isStale, !state.value.isEmpty {
            LiveActivitySymbolText(text: state.value, accent: state.accent)
                .font(.headline.monospacedDigit())
                .foregroundStyle(activityAccent(state.accent))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
    }
}

private struct ActivityLockScreenProgress: View {
    let state: NEULumenActivityAttributes.ContentState

    var body: some View {
        let tint = activityAccent(state.accent)
        if let start = state.startDate, let end = state.endDate, start < end {
            ProgressView(timerInterval: start...end, countsDown: false) {
                EmptyView()
            } currentValueLabel: {
                EmptyView()
            }
            .progressViewStyle(.linear)
            .tint(tint)
            .scaleEffect(x: 1, y: 0.75, anchor: .center)
            .accessibilityLabel("当前进度")
        } else if let progress = state.progress {
            ProgressView(value: min(1, max(0, progress)))
                .progressViewStyle(.linear)
                .tint(tint)
                .scaleEffect(x: 1, y: 0.75, anchor: .center)
                .accessibilityLabel("当前进度")
        }
    }
}

private func activityAccent(_ token: String?) -> Color {
    switch token {
    case "blue": return .blue
    case "green": return .green
    case "orange": return .orange
    case "pink": return .pink
    case "purple": return .purple
    default: return .cyan
    }
}

@main
struct NEULumenLiveActivityBundle: WidgetBundle {
    var body: some Widget {
        NEULumenLiveActivity()
        NEULumenNextCourseWidget()
        NEULumenTodayScheduleWidget()
        NEULumenAssignmentsWidget()
        NEULumenCampusLauncherWidget()
        if #available(iOS 18.0, *) {
            NEULumenScheduleControl()
        }
        if #available(iOS 18.0, *) {
            NEULumenCampusMapControl()
        }
    }
}

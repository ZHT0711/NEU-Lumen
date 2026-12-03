import CryptoKit
import UIKit

struct ScheduledLiveActivitySelection {
    let event: ScheduledLiveActivityPlan.Event
    let label: String

    static func course(_ course: CourseOccurrence) -> Self? {
        guard course.slot.kind == "course", (0..<1440).contains(course.slot.startMinutes),
              let startsAt = CampusReminderPolicy.clock(day: course.date, minutes: course.slot.startMinutes) else { return nil }
        return .init(event: .init(source: .course(day: PortalDate.isoDay(course.date)),
                                  key: key(for: course.id), startsAt: startsAt),
                     label: course.slot.name)
    }

    static func exam(_ exam: AcademicExam, term: String) -> Self? {
        guard !term.isEmpty, let startsAt = exam.start else { return nil }
        return .init(event: .init(source: .exam(term: term), key: key(for: exam.id + "\n" + exam.title),
                                  startsAt: startsAt),
                     label: exam.title)
    }

    private static func key(for identity: String) -> String {
        SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

@available(iOS 26.0, *)
@MainActor
extension ScheduledLiveActivitySelection {
    func listRow(environment: AppEnvironment, presenter: UIViewController) -> CampusListRow? {
        let manager = environment.liveActivityManager
        if manager.scheduledCountdown?.event == event {
            let cancel: (() -> Void)? = manager.isChangingScheduledCountdown ? nil : { manager.cancelScheduledCountdown() }
            return .text("取消实时活动预约", icon: "timer", action: cancel)
        }
        guard ScheduledLiveActivityPlan(event: event, leadMinutes: 5, now: Date()) != nil else { return nil }
        let epoch = environment.session.requestEpoch
        let action: (() -> Void)? = manager.isChangingScheduledCountdown ? nil : { [weak presenter] in
            if let presenter { showLeadOptions(environment: environment, presenter: presenter, epoch: epoch) }
        }
        return .text("预约实时活动", icon: "timer", action: action)
    }

    private func showLeadOptions(environment: AppEnvironment, presenter: UIViewController, epoch: UUID) {
        guard epoch == environment.session.requestEpoch, let account = environment.liveActivityAccount else { return }
        let now = Date()
        let leads = ScheduledLiveActivityPlan.leadTimes.filter {
            ScheduledLiveActivityPlan(event: event, leadMinutes: $0, now: now) != nil
        }
        guard !leads.isEmpty else { return }
        let time = LiveActivityDataPolicy.dateText(event.startsAt, format: "M月d日 HH:mm", calendar: CampusReminderPolicy.calendar)
        let replacement = environment.liveActivityManager.scheduledCountdown != nil ? "本次会替换现有预约。" : ""
        let message = "\(label) · \(time)（北京时间）。届时系统会开始显示倒计时并发出提示。锁屏只显示倒计时，详细安排可在应用内查看。\(replacement)"
        let alert = UIAlertController(title: "何时开始倒计时？", message: message, preferredStyle: .alert)
        for minutes in leads {
            alert.addAction(UIAlertAction(title: "提前 \(minutes) 分钟", style: .default) { [weak presenter] _ in
                Task { @MainActor in
                    do {
                        try await environment.liveActivityManager.scheduleCountdown(event: event, leadMinutes: minutes,
                                                                                    account: account) {
                            guard environment.session.requestEpoch == epoch, environment.liveActivityAccount == account else { return false }
                            return environment.repository.scheduledLiveActivityIsCurrent(event) == true
                        }
                    } catch {
                        guard let presenter, presenter.viewIfLoaded?.window != nil else { return }
                        let alert = UIAlertController(title: "无法预约实时活动", message: error.localizedDescription, preferredStyle: .alert)
                        alert.addAction(UIAlertAction(title: "好", style: .cancel))
                        presenter.present(alert, animated: true)
                    }
                }
            })
        }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        presenter.present(alert, animated: true)
    }
}

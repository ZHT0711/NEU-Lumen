import UIKit
import UniformTypeIdentifiers

/// Text and iCalendar use the same explicit selection. No account identifiers,
/// assignment details or stored calendar permissions are needed to share.
final class CourseShareConfirmationController: CampusListController {
    private let courses: [CourseOccurrence]
    private let isCurrent: () -> Bool
    private var selected: IndexSet
    private var includeTeacher = false
    private var calendarFile = false

    init(courses: [CourseOccurrence], isCurrent: @escaping () -> Bool) {
        let allowed = courses.filter { $0.shareContent != nil }
        self.courses = allowed
        self.isCurrent = isCurrent
        selected = allowed.count == 1 ? [0] : []
        super.init()
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "分享课程"
        navigationItem.largeTitleDisplayMode = .never
        navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .cancel, primaryAction: UIAction { [weak self] _ in
            guard let self else { return }
            if self.navigationController?.viewControllers.first === self { self.dismiss(animated: true) }
            else { self.navigationController?.popViewController(animated: true) }
        })
        navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .action, primaryAction: UIAction { [weak self] _ in
            self?.share()
        })
        render()
    }

    private func render() {
        navigationItem.rightBarButtonItem?.isEnabled = !selected.isEmpty
        navigationItem.rightBarButtonItem?.accessibilityLabel = "分享已选的 \(selected.count) 节课"
        var rows: [CampusListRow] = courses.enumerated().compactMap { index, course in
            guard let text = course.shareContent?.text(includeTeacher: includeTeacher) else { return nil }
            if courses.count == 1 { return .text(text, identifier: "course.share.preview") }
            let included = selected.contains(index)
            return .text(text, detail: included ? "已选择" : "未选择", icon: included ? "checkmark.circle.fill" : "circle",
                         identifier: "course.share.preview", hint: included ? "取消选择这节课" : "选择这节课",
                         action: { [weak self] in
                guard let self else { return }
                if self.selected.contains(index) { self.selected.remove(index) } else { self.selected.insert(index) }
                self.render()
            })
        }
        if courses.contains(where: { $0.shareContent?.hasTeacher == true }) {
            rows.append(.toggle("包含教师姓名", isOn: includeTeacher) { [weak self] enabled in
                self?.includeTeacher = enabled
                self?.render()
            })
        }
        var preview = CampusListSection(title: "分享预览 · 已选 \(selected.count) 节", rows: rows)
        if courses.count > 1 {
            preview.headerActionTitle = selected.count == courses.count ? "取消全选" : "全选"
            preview.headerAction = { [weak self] in
                guard let self else { return }
                self.selected = self.selected.count == self.courses.count ? [] : IndexSet(self.courses.indices)
                self.render()
            }
        }
        let file = CampusListRow.toggle("分享为日历文件（.ics）", isOn: calendarFile) { [weak self] enabled in
            self?.calendarFile = enabled
            self?.render()
        }
        let note = calendarFile ? "文件按北京时间生成。导入后不会自动跟随调课更新，重复导入可能产生副本。"
                                : "以文字分享所选课程的日期、时间和地点。考试和私人日程已排除。"
        let format = CampusListSection(title: "分享方式", footer: note, rows: [file])
        apply(sections: courses.count == 1 ? [preview, format] : [format, preview], refresh: nil, scrollActivity: nil)
    }

    private func share() {
        guard navigationController?.topViewController === self,
              viewIfLoaded?.window?.windowScene?.activationState == .foregroundActive,
              presentedViewController == nil, let button = navigationItem.rightBarButtonItem, !selected.isEmpty else { return }
        guard isCurrent() else { explain("课表或账号已有变化，请关闭后重新选择课程。"); return }
        let chosen = selected.map { courses[$0] }
        let sheet: UIActivityViewController
        if calendarFile {
            guard let type = UTType(filenameExtension: "ics"),
                  let data = CourseCalendarFile.data(for: chosen, includeTeacher: includeTeacher) else {
                explain("无法生成日历文件，请检查课程时间，或切换为文字分享。")
                return
            }
            let provider = NSItemProvider()
            provider.suggestedName = "NEU-Lumen.ics"
            provider.registerDataRepresentation(forTypeIdentifier: type.identifier, visibility: .all) { completion in
                completion(data, nil)
                return nil
            }
            let configuration = UIActivityItemsConfiguration(itemProviders: [provider])
            sheet = UIActivityViewController(activityItemsConfiguration: configuration)
        } else {
            let text = chosen.compactMap { $0.shareContent?.text(includeTeacher: includeTeacher) }.joined(separator: "\n\n")
            sheet = UIActivityViewController(activityItems: [text], applicationActivities: nil)
        }
        sheet.popoverPresentationController?.sourceItem = button
        present(sheet, animated: true)
    }

    private func explain(_ message: String) {
        let alert = UIAlertController(title: "未能分享", message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "好", style: .cancel))
        present(alert, animated: true)
    }
}

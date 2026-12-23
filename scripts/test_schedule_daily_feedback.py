"""Source contracts for timetable UI entry points; no claim about physical playback."""
from pathlib import Path
import unittest

SCHEDULE = Path(__file__).resolve().parents[1] / "NEU-Lumen/Features/Schedule"
VIEW = (SCHEDULE / "ScheduleView.swift").read_text()
SETTINGS = (SCHEDULE / "ScheduleSettingsSheet.swift").read_text()


class TimetableFeedbackContracts(unittest.TestCase):
    def test_reminder_commit_requires_confirmation_in_the_same_session(self):
        action = VIEW.split("private func openAgendaItem(", 1)[1].split("} else if let event", 1)[0]
        self.assertIn('UIAlertAction(title: "取消", style: .cancel)', action)
        confirm = action.index('UIAlertAction(title: "标记完成"')
        self.assertLess(action.index("let expectedEpoch = environment.session.requestEpoch"), confirm)
        guard = action.index("requestEpoch == expectedEpoch", confirm)
        self.assertLess(guard, action.index("completeReminder(id: item.id)"))
        self.assertEqual(action.count("completeReminder("), 1)

    def test_new_event_and_daily_list_share_the_browsed_date(self):
        self.assertIn("AddEventController(date: selectedDate", VIEW)
        self.assertIn("dailySection(snapshot, date: selectedDate", VIEW)
        self.assertIn("occurs(on: selectedDate)", VIEW)
        self.assertIn('UISegmentedControl(items: ["周课表", "日课表"])', VIEW)
        self.assertIn("UISwipeGestureRecognizer", VIEW)
        self.assertIn("self?.openCourse(", VIEW)
        self.assertIn("case .saved", VIEW)

    def test_time_line_is_behind_the_course_content(self):
        grid = VIEW.split("private final class TimetableGridView:", 1)[1]
        self.assertLess(grid.index("addSubview(nowLine)"), grid.index("day.blocks.forEach"))

    def test_week_controls_share_a_single_selection_boundary(self):
        for command in (".previous", ".next", ".today", ".select(target)"):
            self.assertIn(f"changeWeek({command})", VIEW)
        self.assertIn("self?.changeWeek($0)", VIEW)
        action = VIEW.split("private func changeWeek(", 1)[1].split("private func ", 1)[0]
        guard = action.index("guard newOffset != weekOffset else { return }")
        assign = action.index("weekOffset = newOffset")
        tick = action.index(".selectionChanged()")
        self.assertLess(guard, assign)
        self.assertLess(assign, tick)
        self.assertLess(tick, action.index("startWeekLoad()"))
        # Includes refresh, lifecycle/reload and the course-block tap handler.
        self.assertEqual(VIEW.count(".selectionChanged()"), 1)

    def test_today_uses_offset_zero_even_if_header_is_from_last_week(self):
        action = VIEW.split("private func changeWeek(", 1)[1].split("private func ", 1)[0]
        self.assertIn("case .today: 0", action)
        self.assertIn("case .previous: weekOffset - 1", action)
        self.assertIn("case .next: weekOffset + 1", action)
        self.assertIn("case .select(let target): target - currentWeekNumber", action)
        self.assertIn("primaryAction: UIAction { _ in changeWeek(.today) }", VIEW)

    def test_only_a_successfully_applied_calibration_change_confirms(self):
        self.assertIn('button("保存学期校准")', SETTINGS)
        self.assertIn("self?.saveSemester()", SETTINGS)
        action = SETTINGS.split("private func saveSemester()", 1)[1].split("private func ", 1)[0]
        self.assertIn("let changed = original != configuration", action)
        self.assertNotIn("configuration != settings.configuration", action)
        self.assertIn("applied = settings.save(configuration, replacing: original)", action)
        self.assertIn("let original = editingOriginal", action)
        before, result = action.split("if applied {", 1)
        success, failure = result.split("} else {", 1)
        self.assertLess(before.index("let changed = original != configuration"),
                        before.index("settings.save(configuration, replacing:"))
        self.assertIn("if changed { confirmSemesterSave() }", success)
        self.assertIn("feedback.notificationOccurred(.success)", SETTINGS)
        self.assertIn("message.text", success)
        self.assertIn("message.text", failure)
        self.assertNotIn("confirmSemesterSave()", failure)
        self.assertEqual(SETTINGS.count("notificationOccurred("), 1)

        # Stale edits and overlaps are rejected before touching save(_:replacing:).
        stale = action.index("if let original, !settings.configurations.contains(original)")
        overlap = action.index("周次重叠")
        save = action.index("applied = settings.save(")
        self.assertLess(stale, save)
        self.assertLess(overlap, save)
        self.assertIn("editingEpoch == environment.session.requestEpoch", action)
        self.assertIn("Semester.weekStart(of: Semester.displayWeekNumber(containing: weekStart.date))", action)

        # Uses repository wiring and supports selecting, adding, editing, and deleting one term.
        self.assertIn("environment.repository.semesterSettings", SETTINGS)
        self.assertNotIn("SemesterSettings.shared", SETTINGS)
        self.assertNotIn("confirmReset", SETTINGS)
        self.assertNotIn(".reset()", SETTINGS)
        self.assertNotIn("removeAll", SETTINGS)
        self.assertIn('private lazy var addButton = button("新增学期")', SETTINGS)
        self.assertIn("private func newDraft()", SETTINGS)
        self.assertIn("savedList", SETTINGS)
        self.assertIn("settings.configurations", SETTINGS)
        self.assertIn("Semester.displayWeekNumber(containing: referenceDate)", SETTINGS)
        self.assertIn("environment.repository.timetableTimeline.period(at:", SETTINGS)
        self.assertIn("Semester.weekStart(of: $0.weeks.lowerBound)", SETTINGS)
        self.assertIn("examWeeks: 0", SETTINGS)
        self.assertIn("周一", SETTINGS)
        self.assertIn("周日", SETTINGS)
        self.assertIn("init(environment: AppEnvironment, referenceDate: Date = Date(), onClose: @escaping () -> Void)", SETTINGS)

        # Personal terms apply by date, so last-saved/bundled is never presented as current.
        self.assertNotIn("configurations.last", SETTINGS)
        self.assertNotIn("当前使用", SETTINGS)
        self.assertIn('parts.append("正在浏览")', SETTINGS)
        self.assertIn('parts.append("正在编辑")', SETTINGS)
        list_body = SETTINGS.split("private func refreshSemesterList()", 1)[1].split("private func updateFirstUseNote(", 1)[0]
        self.assertIn("let browsed = covers(configuration, sunday: referenceWeekSunday)", list_body)
        status = SETTINGS.split("private func updateStatusLabels()", 1)[1].split("private func previewText()", 1)[0]
        self.assertIn("正在浏览", status)
        self.assertIn("正在编辑", status)
        self.assertIn("covers($0, sunday: referenceWeekSunday)", status)
        self.assertNotIn(".bundled", status)

        # The page observes repository-owned activation instead of activating storage itself.
        self.assertNotIn("settings.activate(account:", SETTINGS)
        observe = SETTINGS.split("private func observeRules()", 1)[1].split("private var referenceWeekNumber", 1)[0]
        self.assertIn("let active = !account.isEmpty && settings.isActive(for: account)", observe)
        self.assertIn("else if active != settingsActive", observe)
        self.assertIn("loadSelectionForReferenceWeek()", observe)

        # The Sunday ending the display week is seven days after its portal key.
        self.assertIn("Semester.monday(of: referenceWeekNumber)", status)
        self.assertIn("Semester.weekStart(of: referenceWeekNumber + 1)", status)
        self.assertIn("crossYear", SETTINGS)
        self.assertIn('includeYear ? "yyyy年M月d日" : "M月d日"', SETTINGS)

        # Deletion requires confirmation and an unchanged account epoch.
        delete = SETTINGS.split("private func confirmDeleteSelected()", 1)[1].split("private func ", 1)[0]
        confirm = delete.index('UIAlertAction(title: "删除所选学期", style: .destructive)')
        self.assertIn('UIAlertAction(title: "取消", style: .cancel', delete)
        self.assertLess(delete.index("let expectedEpoch = environment.session.requestEpoch"), confirm)
        self.assertLess(delete.index('let expectedAccount = environment.liveActivityAccount ?? ""'), confirm)
        self.assertLess(delete.index("environment.session.requestEpoch == expectedEpoch", confirm),
                        delete.index("settings.remove(original)"))
        self.assertIn("environment.liveActivityAccount == expectedAccount", delete)
        self.assertIn("settings.isActive(for: expectedAccount)", delete)
        self.assertEqual(delete.count("settings.remove("), 1)

    def test_settings_wait_for_repository_context_before_editing(self):
        observe = SETTINGS.split("private func observeRules()", 1)[1].split("private var referenceWeekNumber", 1)[0]
        tracked = observe.split("withObservationTracking {", 1)[1].split("} onChange:", 1)[0]
        self.assertIn("environment.repository.academicRequestContext", tracked)
        self.assertIn("context?.account == account && context?.epoch == request", observe)

        active = SETTINGS.split("private var isCurrentAccountActive: Bool", 1)[1].split(
            "private func availableConfigurations()", 1)[0]
        self.assertIn("activeAccount == currentAccount", active)
        self.assertIn("let context = environment.repository.academicRequestContext", active)
        self.assertIn("context.account == activeAccount", active)
        self.assertIn("context.epoch == environment.session.requestEpoch", active)
        self.assertIn("semesterSettings.isActive(for: activeAccount)", active)

        inactive = SETTINGS.split("private func loadDraftUntilSettingsActivate()", 1)[1].split(
            "private func loadSelectionForReferenceWeek", 1)[0]
        self.assertIn("resetDraft()", inactive)
        self.assertNotIn("prefillDraftForReferenceWeek()", inactive)
        reset = SETTINGS.split("private func resetDraft()", 1)[1].split(
            "private func loadSelectionForReferenceWeek", 1)[0]
        self.assertIn('name.text = ""', reset)

        prefill = SETTINGS.split("private func prefillDraftForReferenceWeek()", 1)[1].split(
            "private func newDraft()", 1)[0]
        self.assertLess(prefill.index("guard isCurrentAccountActive else"), prefill.index("timetableTimeline.period"))

        labels = SETTINGS.split("private func updateDraftLabels()", 1)[1].split(
            "private func confirmSemesterSave", 1)[0]
        for control in ("name", "weekStart", "teaching", "exams", "holidayEnabled", "overrideDate", "sourceDate"):
            self.assertIn(f"{control}.isEnabled = active", labels)
        self.assertIn("ruleButtons.forEach { $0.isEnabled = active }", labels)
        self.assertIn('weekPreview.text = active ? previewText() : "当前账号载入后可编辑个人学期。"', labels)
        self.assertIn("refreshButton.isEnabled = active && refreshTask == nil", labels)

        for name in ("newDraft()", "select(_ configuration: SemesterConfiguration)", "saveSemester()",
                     "confirmDeleteSelected()", "setRule(_ rule: SchoolDayOverride?)"):
            body = SETTINGS.split(f"private func {name}", 1)[1].split("private func ", 1)[0]
            self.assertIn("guard isCurrentAccountActive", body, name)
        replacement = SETTINGS.split("private lazy var replacementButton", 1)[1].split(
            "private lazy var refreshButton", 1)[0]
        self.assertIn("guard let self, self.isCurrentAccountActive else { return }", replacement)
        holiday_action = SETTINGS.split("holidayEnabled.addAction", 1)[1].split("entries.axis", 1)[0]
        self.assertIn("guard self.isCurrentAccountActive else", holiday_action)
        refresh = SETTINGS.split("private func refreshYear()", 1)[1].split("private func configureDate", 1)[0]
        self.assertIn("guard isCurrentAccountActive, refreshTask == nil", refresh)
        self.assertIn("self?.updateDraftLabels()", refresh)

    def test_inactive_settings_hide_previous_account_rules(self):
        available = SETTINGS.split("private func availableConfigurations()", 1)[1].split(
            "private func loadDraftUntilSettingsActivate", 1)[0]
        self.assertIn("guard isCurrentAccountActive else { return [] }", available)

        observe = SETTINGS.split("private func observeRules()", 1)[1].split("private var referenceWeekNumber", 1)[0]
        section = observe.split("holidayEnabled.isOn", 1)[1].split("updateOverrideDate()", 1)[0]
        self.assertIn('holidayStatus.text = active ? status : ""', section)
        self.assertIn("if !active {", section)
        self.assertIn("当前账号载入后可查看和设置调课。", section)
        self.assertLess(section.index("if !active {"), section.index("for day in overrides.keys.sorted()"))

        override = SETTINGS.split("private func updateOverrideDate()", 1)[1].split(
            "private func refreshYear()", 1)[0]
        guard = override.split("guard isCurrentAccountActive else {", 1)[1].split("}", 1)[0]
        self.assertIn("当前账号载入后可查看和设置调课。", guard)
        self.assertIn("replacementButton.isEnabled = false", guard)
        self.assertLess(override.index("return"), override.index("holidays.label"))

    def test_first_use_note_and_semester_list_dates(self):
        note = SETTINGS.split("private func updateFirstUseNote", 1)[1].split(
            "private func semesterRow", 1)[0]
        self.assertNotIn("下方草稿不会覆盖", note)
        self.assertNotIn("内置与教务学期不会被覆盖", SETTINGS)
        self.assertIn('"正在等待当前账号载入个人学期。"', note)
        self.assertIn('"还没有个人学期。下方已按正在浏览的周预填草稿，填写名称并保存后会成为你的第一个个人学期。"', note)

        subtitle = SETTINGS.split("private func subtitleText", 1)[1].split(
            "private func updateStatusLabels", 1)[0]
        self.assertIn("includeYears: true", subtitle)
        range_body = SETTINGS.split("private func rangeText", 1)[1].split("private func dayText", 1)[0]
        self.assertIn("includeYears: Bool = false", range_body)
        self.assertIn("includeYears ||", range_body)

if __name__ == "__main__":
    unittest.main()

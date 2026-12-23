"""Native schedule equivalence, cache behavior and optimized data-preparation benchmark."""
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]


class SchedulePerformanceTests(unittest.TestCase):
    def test_native_schedule_pipeline(self):
        swift = shutil.which('swiftc')
        if not swift:
            self.skipTest('Swift compiler unavailable on this host')
        sources = [
            'Core/Support/JSONHelpers.swift', 'Core/Models/PortalModels.swift',
            'Core/Models/CourseModels.swift', 'Core/Models/HolidayRules.swift',
            'Core/Models/SystemAgendaReadPolicy.swift', 'Core/Models/StudyTimeWindow.swift',
            'Core/Models/PlannerConflict.swift', 'Core/Models/CourseCalendarFile.swift',
            'Core/Models/TimetableSemester.swift', 'Core/Services/Semester.swift',
            'Core/Models/AcademicQueries.swift', 'Core/Models/ScheduleTimeline.swift',
            'Core/Models/TimetableCoverage.swift', 'Core/Models/TimetableCourseSearch.swift',
        ]
        with tempfile.TemporaryDirectory(prefix='lumen-schedule-') as temporary:
            binary = Path(temporary) / 'schedule-tests'
            subprocess.run([swift, '-swift-version', '5', '-warnings-as-errors', '-O',
                            *[str(ROOT / 'NEU-Lumen' / path) for path in sources],
                            str(ROOT / 'Tests/SchedulePerformance/StudyTimeWindowTests.swift'),
                            str(ROOT / 'Tests/SchedulePerformance/PlannerConflictTests.swift'),
                            str(ROOT / 'Tests/SchedulePerformance/CourseCalendarFileTests.swift'),
                            str(ROOT / 'Tests/SchedulePerformance/ScheduleTimelineTests.swift'),
                            str(ROOT / 'Tests/SchedulePerformance/SemesterSettingsTests.swift'),
                            str(ROOT / 'Tests/SchedulePerformance/TimetableCoverageTests.swift'),
                            str(ROOT / 'Tests/SchedulePerformance/TimetableCourseSearchTests.swift'),
                            str(ROOT / 'Tests/SchedulePerformance/main.swift'), '-o', str(binary)], check=True)
            subprocess.run([str(binary)], check=True)

    def test_timetable_terms_integration(self):
        swift = shutil.which('swiftc')
        if not swift:
            self.skipTest('Swift compiler unavailable on this host')
        repository = (ROOT / 'NEU-Lumen/Core/Services/PortalRepository.swift').read_text(encoding='utf-8')
        fixture = (ROOT / 'Tests/SchedulePerformance/TimetableTermsFixture.swift').read_text(encoding='utf-8')

        def production(start, end):
            begin = repository.index(start)
            return repository[begin:repository.index(end, begin)]

        production_methods = '\n'.join([
            production('    func loadWeek(containing date:', '    /// 某教学周（周日开始）的门户事件'),
            production('    private func saveTimetableWeek(', '    private func persistTimetable()'),
            production('    private var requestContext: RepositoryRequestContext? {', '    /// Bind a presented editor'),
            production('    private var currentAccountKey: String? {', '    private var appsLoaded = false'),
            production('    private func withRecovery<T>(retryInterruptedRequest: Bool = true,', '    /// 单接口拉取，失败返回 nil'),
            production('    var academicRequestContext: RepositoryRequestContext? { requestContext }', '    var academicPageSnapshot: AcademicPageSnapshot? {'),
            production('    func academicPayload(for key: AcademicQueryKey) -> AcademicQueryPayload? {', '    func academicUpdatedAt(for key: AcademicQueryKey) -> Date? {'),
            production('    func loadAcademicQuery(_ key: AcademicQueryKey, force: Bool = false) async {', '    /// 浏览器必须先核对官方 currentUser.userId'),
            production('    func academicExams(term: String) -> [AcademicExam] { academicExamCache[term] ?? [] }', '    private func loadScheduleExams(force: Bool) async {'),
            production('    func loadAcademicExams(term: String, force: Bool = false) async {', '    func reminderSnapshot(preferences: CampusReminderPreferences, now: Date = Date()) -> CampusReminderSnapshot {'),
        ])
        marker = '    // PRODUCTION_ACADEMIC_CODE\n'
        self.assertEqual(fixture.count(marker), 1)
        harness_source = fixture.replace(marker, production_methods)

        store = (ROOT / 'NEU-Lumen/Core/Persistence/CampusScheduleCacheStore.swift').read_text(encoding='utf-8')
        snapshot = store[store.index('struct CampusScheduleCacheStore {'):store.index('    private let url: URL')]
        harness_source += '\n' + snapshot + '}\n'
        with tempfile.TemporaryDirectory(prefix='lumen-timetable-') as temporary:
            harness = Path(temporary) / 'TimetableTermsHarness.swift'
            harness.write_text(harness_source, encoding='utf-8')
            binary = Path(temporary) / 'timetable-terms-tests'
            sources = [
                'Core/Support/LoadState.swift', 'Core/Support/JSONHelpers.swift',
                'Core/Networking/NetworkError.swift', 'Core/Models/DataReliability.swift',
                'Core/Models/AcademicQueries.swift', 'Core/Models/ScheduleTimeline.swift',
                'Core/Models/PortalModels.swift', 'Core/Models/CourseModels.swift',
                'Core/Models/HolidayRules.swift', 'Core/Models/TimetableCoverage.swift',
                'Core/Models/TimetableSemester.swift', 'Core/Services/Semester.swift',
                'Core/Services/TimetableTerms.swift', 'Core/Models/TimetableCourseSearch.swift',
                'Core/Models/TimetableSearchInput.swift',
            ]
            subprocess.run([swift, '-swift-version', '5', '-warnings-as-errors', '-parse-as-library',
                            *[str(ROOT / 'NEU-Lumen' / path) for path in sources],
                            str(harness), '-o', str(binary)], check=True)
            subprocess.run([str(binary)], check=True, cwd=ROOT, timeout=60)


if __name__ == '__main__':
    unittest.main(verbosity=2)

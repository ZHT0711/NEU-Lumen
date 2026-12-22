"""Exercise exam alarm storage and the exam list offline, with in-memory OS boundaries."""
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / 'NEU-Lumen'
ACADEMIC = APP / 'Features/Academic'


def section(text, start, end):
    index = text.index(start)
    return text[index:text.index(end, index)]


class ExamAlarmTests(unittest.TestCase):
    def test_multiple_sittings(self):
        store = (APP / 'Core/Services/AcademicExamAlarmStore.swift').read_text(encoding='utf-8')
        store = store.replace('import AlarmKit', '').replace('import SwiftUI', '')
        store = store.replace('UserDefaults', 'MemoryDefaults')
        # Preserve permission checks, persistence, cancellation, async handoff and session lookup.
        store = store.replace(section(store, '        let attributes = AlarmAttributes(', '        do {'),
                              '        let configuration = fireAt\n')
        store = store.replace(section(store, '    private static func presentation()', '    enum AlarmIssue:'), '')
        store = store.replace(section(store, '@available(iOS 26.0, *)\nprivate struct ExamAlarmMetadata:',
                                      'extension SessionStore {'), '')
        # Use the real search and section builders. Omit unrelated header actions and UIKit presentation.
        page = (ACADEMIC / 'AcademicServicesView.swift').read_text(encoding='utf-8')
        page = page[page.index('final class AcademicExamsController:'):]
        methods = section(page, '    private func makeSections()', '    private func updateTermMenu()')
        header = section(methods, '        var rows: [CampusListRow]', '        return [CampusListSection(rows: rows)]')
        methods = methods.replace(header, '        let rows: [CampusListRow] = []\n')
        alarm = (ACADEMIC / 'AcademicExamAlarmView.swift').read_text(encoding='utf-8')
        row = section(alarm, '    static func listRow(exam:', '        let epoch = environment.session.requestEpoch')
        row += '        return .text("考试闹钟", detail: published, icon: "alarm")\n    }\n'
        fixture = (ROOT / 'Tests/ExamAlarm/AlarmTests.swift').read_text(encoding='utf-8')
        fixture = fixture.replace('    // Exam list methods', methods).replace('    // Alarm row', row)
        models = ['AcademicQueries', 'AcademicQueryParser', 'AcademicServices', 'AcademicExamAlarmPolicy']
        with tempfile.TemporaryDirectory(prefix='lumen-exam-alarm-') as temp:
            source = Path(temp) / 'AlarmTests.swift'
            source.write_text(store + '\n' + fixture, encoding='utf-8')
            binary = Path(temp) / 'alarm-tests'
            subprocess.run(['swiftc', '-swift-version', '5', '-warnings-as-errors', '-parse-as-library',
                            *(APP / f'Core/Models/{name}.swift' for name in models), source, '-o', binary], check=True)
            subprocess.run([binary], check=True, timeout=30)


if __name__ == '__main__':
    unittest.main(verbosity=2)

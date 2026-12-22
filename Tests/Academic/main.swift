import Foundation

let syntheticMenus: [String: Any] = ["code": 0, "datas": [["menuId": "root", "menuName": "合成培养", "children": [
    ["menuId": "plan", "menuName": "合成个人方案", "appName": "pyfagl", "menuCode": "pyfacxcd"],
    ["menuId": "external", "menuName": "学校提供的其他业务", "entry": "http://example.neu.edu.cn:8080/query?a=1#tab"]]]]]
let serviceMenus = try AcademicServiceParser.menus(syntheticMenus)
precondition(serviceMenus.count == 2 && serviceMenus[0].category == "合成培养")
precondition(serviceMenus[0].url?.path == "/jwapp/sys/pyfagl/*default/index.do" && serviceMenus[0].url?.fragment == "/pyfacxcd")
precondition(serviceMenus[1].url?.port == 8080 && serviceMenus[1].url?.fragment == "tab")
precondition(AcademicServiceParser.schoolURL("javascript:alert(1)") == nil)
let examRow: [String: Any] = ["taskId": "synthetic-exam", "courseDesc": "合成高等数学", "examDate": "2026-12-01",
                              "startTime": "14:00", "examTimeDescription": "14:00–16:00", "examPlace": "A101", "examSeatNo": 12]
func parseExams(_ rows: [[String: Any]]) throws -> [AcademicExam] {
    try AcademicServiceParser.exams(["code": 0, "datas": rows], term: "synthetic")
}
let exams = try parseExams([examRow])
precondition(exams.count == 1 && exams[0].seat == "12" && exams[0].start != nil)
precondition(exams[0].end == AcademicServiceParser.examDate(day: "2026-12-01", time: "16:00"))
let incompleteExam = try AcademicServiceParser.exams(["code": 0, "datas": [
    ["courseDesc": "缺少结束时间", "examDate": "2026-12-01", "startTime": "14:00"],
    ["courseDesc": "时间范围", "examDate": "2026-12-01", "examTimeDescription": "09:00至11:00"],
    ["courseDesc": "无效结束", "examDate": "2026-12-01", "startTime": "14:00", "endTime": "13:00"]
]], term: "synthetic")
precondition(incompleteExam[0].start != nil && incompleteExam[0].end == nil)
precondition(incompleteExam[0].timetableClock?.day == "2026-12-01")
precondition(incompleteExam[0].timetableClock?.start == 840 && incompleteExam[0].timetableClock?.end == nil)
precondition(exams[0].timetableClock?.start == 840 && exams[0].timetableClock?.end == 960)
let descriptionOnly = try AcademicServiceParser.exams(["code": 0, "datas": [
    ["courseDesc": "仅公布开考时间", "examDate": "2026-12-01", "examTimeDescription": "16:00"],
    ["courseDesc": "仅公布日期", "examDate": "2026-12-01"],
    ["courseDesc": "优先使用有效结束", "examDate": "2026-12-01", "startTime": "14:00", "endTime": "13:00", "examTimeDescription": "14:00–16:00"]
]], term: "synthetic")
precondition(descriptionOnly[0].timetableClock?.start == 960 && descriptionOnly[0].timetableClock?.end == nil)
precondition(descriptionOnly[1].timetableClock == nil)
precondition(descriptionOnly[2].timetableClock?.end == 960)
precondition(incompleteExam[1].start == AcademicServiceParser.examDate(day: "2026-12-01", time: "09:00"))
precondition(incompleteExam[1].end == AcademicServiceParser.examDate(day: "2026-12-01", time: "11:00"))
precondition(incompleteExam[2].end == nil)
for schoolDay in ["2026/12/01", "2026年12月01日", "2026年12月1日", "2026/12/1"] {
    let rows = try AcademicServiceParser.exams(["code": 0, "datas": [
        ["courseDesc": "格式兼容", "examDate": schoolDay, "examTimeDescription": "14：00～16：00"]
    ]], term: "synthetic")
    precondition(rows.first?.dateText == "2026-12-01")
    precondition(rows.first?.start == exams[0].start && rows.first?.end == exams[0].end)
}

precondition(AcademicServiceParser.examDate(day: "2026-12-01", time: "24:00") == nil)
precondition(AcademicServiceParser.examDate(day: "2026-02-30", time: "14:00") == nil)
let variedTimes = try AcademicServiceParser.exams(["code": 0, "datas": [
    ["courseDesc": "带场次", "examDate": "2026-12-01（星期二）", "examTimeDescription": "第 3 场（14：00－16：00）"],
    ["courseDesc": "完整日期", "examTimeDescription": "2026年12月1日 星期二 14:00 — 16:00 （120分钟）"],
    ["courseDesc": "日期与时间", "examDate": "20261201", "startTime": "2026-12-01 14:00:00", "endTime": "2026-12-01 16:00:00"],
    ["courseDesc": "紧凑时间", "examDate": "2026.12.01", "startTime": "1400", "endTime": "1600"],
    ["courseDesc": "日期时间戳", "examDate": 1796054400000, "examTimeDescription": "下午 14:00 至 16:00"],
    ["courseDesc": "时间藏在日期列", "examDate": "2026/12/1 14:00~16:00"],
    ["courseDesc": "时间戳", "startTime": 1796104800000, "endTime": 1796112000],
    ["courseDesc": "完整起止", "examTimeDescription": "2026-12-01 14:00—2026-12-01 16:00"],
    ["courseDesc": "带节次编号", "examDate": "2026-12-1", "startTime": "14:00", "examTimeDescription": "第5-6节 14:00--16:00"]
]], term: "synthetic")
for row in variedTimes {
    guard row.start == exams[0].start, row.end == exams[0].end, row.timetableClock?.day == "2026-12-01" else {
        print("Incomplete exam projection: \(row.title)"); exit(1)
    }
}
let unsafeTimes = try AcademicServiceParser.exams(["code": 0, "datas": [
    ["courseDesc": "日期未公布", "examTimeDescription": "14:00-16:00"],
    ["courseDesc": "只有日期", "examDate": "2026-12-01 00:00:00", "examTimeDescription": "时间待定"],
    ["courseDesc": "无效分钟", "examDate": "2026-12-01", "examTimeDescription": "13:75-16:00"],
    ["courseDesc": "与开考时间冲突", "examDate": "2026-12-01", "startTime": "14:00", "examTimeDescription": "09:00-16:00"],
    ["courseDesc": "日期不一致", "examDate": "2026-12-01", "startTime": "2026-12-02 14:00:00", "endTime": "2026-12-02 16:00:00"],
    ["courseDesc": "指引含多个时间", "examDate": "2026-12-01", "examTimeDescription": "13:30 入场，14:00 至 16:00"]
]], term: "synthetic")
precondition(unsafeTimes.prefix(3).allSatisfy { $0.start == nil && $0.end == nil })
precondition(unsafeTimes[3].start == exams[0].start && unsafeTimes[3].end == nil)
precondition(unsafeTimes[4].start == nil && unsafeTimes[4].end == nil)
precondition(unsafeTimes[5].start == exams[0].start && unsafeTimes[5].end == exams[0].end)
let reordered = try AcademicServiceParser.exams(["code": 0, "datas": [
    ["courseDesc": "时间范围", "examDate": "2026-12-02", "examTimeDescription": "15:00–17:00"],
    ["courseDesc": "跨日期", "examTimeDescription": "2026-12-01 14:00—2026-12-02 16:00"]
]], term: "synthetic")
precondition(reordered[0].id == incompleteExam[1].id && reordered[1].end == nil)
let beforeExams = AcademicQueryPolicy.schoolDate("2026-11-30")!
let laterExam = try AcademicServiceParser.exams(["code": 0, "datas": [
    ["courseDesc": "合成高等数学", "taskId": "synthetic-exam", "examDate": "2026-12-06", "examTimeDescription": "20:30—22:00"]
]], term: "synthetic")
let changedBatch = ExamCalendarBatch(current: laterExam, previous: exams, now: beforeExams)
precondition(changedBatch.scheduled.count == 1 && changedBatch.withdrawn.isEmpty)
precondition(changedBatch.previousEntries[laterExam[0].id]?.occurrence == exams[0].timetableOccurrence)
let moved = changedBatch.scheduled[0]
precondition(moved.occurrence.slot.examID == exams[0].id && moved.occurrence.slot.weekday == 7)
precondition(moved.end.timeIntervalSince(moved.start) == 90 * 60)
precondition(TimetablePlacement.layout([moved.occurrence], on: moved.occurrence.date).first?.lastPeriod == TimetableClock.periodEnds.count)
let partialBatch = ExamCalendarBatch(current: incompleteExam, previous: exams, now: beforeExams)
precondition(partialBatch.unresolved == 2 && partialBatch.scheduled.count == 1 && partialBatch.withdrawn.isEmpty)
precondition(incompleteExam[0].timetableOccurrence?.slot.hasUnpublishedExamEnd == true)
precondition(ExamCalendarBatch(current: [], previous: exams, now: beforeExams).withdrawn.isEmpty)
// Compare complete service records before projecting them to the minute-level timetable.
let repeated = try parseExams([examRow, examRow])
precondition(repeated == exams + exams)
let previousExam = [incompleteExam[1]]
precondition(ExamCalendarBatch(current: exams, previous: previousExam, now: beforeExams).withdrawn.map(\.exam) == previousExam)
for previous in [[], previousExam] {
    let batch = ExamCalendarBatch(current: repeated, previous: previous, now: beforeExams)
    precondition(batch.scheduled.map(\.exam) == exams && batch.unresolved == 0 && batch.withdrawn.isEmpty)
    let entry = batch.scheduled[0]
    precondition(entry.start == exams[0].start && entry.end == exams[0].end && entry.occurrence == exams[0].timetableOccurrence)
}

func examVariant(_ changes: [String: Any]) throws -> AcademicExam {
    try parseExams([examRow.merging(changes) { _, new in new }])[0]
}
let invalidEnd = try examVariant(["examTimeDescription": "", "endTime": "13:00"])
let untimed = try examVariant(["examTimeDescription": "待定", "startTime": ""])
precondition(invalidEnd.start == exams[0].start && invalidEnd.end == nil && untimed.start == nil && untimed.end == nil)
let independent = try examVariant(["taskId": "independent"])
let shifted = try examVariant(["startTime": "14:00:30", "endTime": "16:00"])
precondition(shifted.start == exams[0].start?.addingTimeInterval(30) && shifted.end == exams[0].end)
let conflicts = try [laterExam[0], examVariant(["examSeatNo": 13]), examVariant(["examPlace": "A102"]),
                     shifted, examVariant(["examType": "补考"]), invalidEnd, untimed]
for conflict in conflicts {
    precondition(conflict.id == exams[0].id && conflict != exams[0])
    for rows in [exams + [conflict], [conflict] + exams, repeated + [conflict]] {
        let batch = ExamCalendarBatch(current: rows + [independent], previous: previousExam, now: beforeExams)
        precondition(batch.scheduled.map(\.exam) == [independent] && batch.unresolved == rows.count)
        precondition(batch.withdrawn.isEmpty, "A conflicting group cannot authorize deleting another exam")
    }
}
for invalid in [invalidEnd, untimed] {
    let batch = ExamCalendarBatch(current: [invalid, invalid], previous: previousExam, now: beforeExams)
    precondition(batch.scheduled.isEmpty && batch.unresolved == 2 && batch.withdrawn.isEmpty)
}
for invalid in [["courseDesc": ""], ["termCode": "other"]] {
    do {
        _ = try parseExams([examRow, examRow.merging(invalid) { _, new in new }])
        preconditionFailure("An invalid service row must reject the entire response")
    } catch AcademicQueryError.invalid { }
}
precondition(ExamCalendarBatch(current: exams, previous: [], now: moved.start).scheduled.isEmpty)
precondition(ExamCalendarBatch(current: [incompleteExam[1]], previous: exams, now: beforeExams).withdrawn.count == 1)
print("Academic calendar: exact repeats, conflicting sittings, invalid rows and withdrawal protection passed")
print("Academic directory/exams: full role tree, original ports/fragments, safe protocols, seat fields and strict school clocks passed")

var checks = 0
func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
    checks += 1
    if !condition() { fatalError("Academic test failed: " + message) }
}
func rejects(_ message: String, _ body: () throws -> Void) {
    checks += 1
    do { try body(); fatalError("Academic test accepted invalid data: " + message) }
    catch { }
}
func envelope(_ data: Any) -> [String: Any] { ["code": "0", "datas": data] }
let path = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "Tests/Academic/fixtures/synthetic.json"
let fixtures = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: path))) as! [String: Any]

try AcademicQueryParser.validateIdentity(fixtures["identity"]!, expectedAccount: "SYNTH-A")
rejects("wrong server account") { try AcademicQueryParser.validateIdentity(fixtures["identity"]!, expectedAccount: "SYNTH-B") }
rejects("unknown server account") { try AcademicQueryParser.validateIdentity(envelope([:]), expectedAccount: "SYNTH-A") }
if case .terms(let terms) = try AcademicQueryParser.decode(fixtures["terms"]!, key: .terms) {
    expect(terms.count == 2, "term list")
    expect(terms[0].current && !terms[1].current, "current term comes only from selected")
}
if case .plans(let plans) = try AcademicQueryParser.decode(fixtures["plans"]!, key: .plans) {
    expect(plans.first?.id == "SYNTH-PLAN-A", "real planId field")
    expect(plans.first?.selected == true, "selected string flag")
}
if case .calendar(let details) = try AcademicQueryParser.decode(fixtures["calendar"]!, key: .calendar("SYNTH-TERM-1")) {
    expect(details.startDate == "2031-09-08", "calendar startDate")
    expect(details.holidays.count == 1, "calendar holiday intervals")
}
if case .calendar(let missing) = try AcademicQueryParser.decode(envelope(NSNull()), key: .calendar("SYNTH-TERM-1")) {
    expect(!missing.hasStructuredDates, "missing date is not a made-up start date")
}
if case .week(let week) = try AcademicQueryParser.decode(fixtures["week"]!, key: .week("2031-11-10")) {
    expect(week.value == "9", "raw official classWeek")
}
if case .week(let week) = try AcademicQueryParser.decode(envelope([:]), key: .week("2031-11-10")) {
    expect(week.value == nil, "missing week not zero")
}
if case .status(let status) = try AcademicQueryParser.decode(fixtures["status"]!, key: .status("SYNTH-PLAN-A")) {
    expect(status.academicRate == 62.5, "official percentage not animation nutrients")
    expect(status.unusualCount == 1 && status.failedCourses.count == 1, "official status fields")
}
if case .status(let status) = try AcademicQueryParser.decode(envelope([:]), key: .status("SYNTH-PLAN-A")) {
    expect(status.academicRate == nil && !status.hasFailedCourseList, "unknown status not completed or empty list")
}
if case .terms(let terms) = try AcademicQueryParser.decode(envelope([]), key: .terms) { expect(terms.isEmpty, "confirmed empty list") }
let invalidResponses: [Any] = [["code":"403", "datas":[]], ["code":"401", "datas":[]], ["code":"200", "datas":[]],
                 ["success":true, "data":[]], ["code":false, "datas":[]], ["code":"0"],
                 envelope(["rows":[]]), envelope(["bad-row"]), envelope([["itemName":"no-code"]])]
for raw in invalidResponses {
    rejects("strict envelope and list shape") { _ = try AcademicQueryParser.decode(raw, key: .terms) }
}
rejects("rate outside percentage range") { _ = try AcademicQueryParser.decode(envelope(["academicRate":101]), key: .status("SYNTH-PLAN-A")) }
rejects("boolean progress") { _ = try AcademicQueryParser.decode(envelope(["academicRate":true]), key: .status("SYNTH-PLAN-A")) }
rejects("non-finite progress") { _ = try AcademicQueryParser.decode(envelope(["academicRate":"nan"]), key: .status("SYNTH-PLAN-A")) }
rejects("fractional anomaly count") { _ = try AcademicQueryParser.decode(envelope(["academicUnusual":1.5]), key: .status("SYNTH-PLAN-A")) }
rejects("duplicate terms") { _ = try AcademicQueryParser.decode(envelope([["itemCode":"SYNTH"], ["itemCode":"SYNTH"]]), key: .terms) }
rejects("invalid date request") { _ = try AcademicQueryKey.week("2031-02-30").path }
rejects("control-character parameter") { _ = try AcademicQueryKey.status("SYNTH\nPLAN").path }
let encodedPath = try AcademicQueryKey.status("SYNTH&PLAN").path
expect(encodedPath == "api/home/student/academic-status.do?planId=SYNTH%26PLAN", "query encoding")
let now = Date(timeIntervalSince1970: 2_000_000_000)
expect(AcademicQueryPolicy.isFresh(now.addingTimeInterval(-299), key: .week("2031-11-10"), now: now), "week fresh")
expect(!AcademicQueryPolicy.isFresh(now.addingTimeInterval(-300), key: .week("2031-11-10"), now: now), "week expires")
expect(!AcademicQueryPolicy.isFresh(now.addingTimeInterval(1), key: .terms, now: now), "future cache not fresh")
let epoch = UUID(), generation = UUID()
let context = RepositoryRequestContext(account: "SYNTH-A", epoch: epoch, generation: generation)
expect(context.matches(account: "SYNTH-A", epoch: epoch, generation: generation), "current context")
expect(!context.matches(account: "SYNTH-B", epoch: epoch, generation: generation), "account switch")
expect(!context.matches(account: "SYNTH-A", epoch: UUID(), generation: generation), "logout and re-login same account")
expect(!context.matches(account: "SYNTH-A", epoch: epoch, generation: UUID()), "A-B-A generation isolation")
let pageURL = URL(string: "https://jwxt.neu.edu.cn/jwapp/sys/synthetic/index.html")!
let page = try AcademicPageReader.decode(fixtures["page"]!, expectedAccount: "SYNTH-A", expectedSourceURL: pageURL, now: now)
expect(page.sourceURL.query == nil, "no auth query persisted")
expect(page.courses.first?.creditsText == "2.5" && page.courses.first?.module == "合成基础模块", "read original page fields")
rejects("different page account") { _ = try AcademicPageReader.decode(fixtures["page"]!, expectedAccount: "SYNTH-B", expectedSourceURL: pageURL) }
rejects("different source URL") { _ = try AcademicPageReader.decode(fixtures["page"]!, expectedAccount: "SYNTH-A", expectedSourceURL: URL(string:"https://example.invalid/jwapp/page")!) }
rejects("unrecognized page not empty curriculum") { _ = try AcademicPageReader.decode(["error":"format"], expectedAccount:"SYNTH-A", expectedSourceURL:pageURL) }
print("Academic Swift parser/policy: \(checks) checks passed (synthetic only)")

func planCourse(_ code: String, status: String?, credits: String?, module: String = "基础", term: String = "第1学期") -> AcademicPageCourse {
    AcademicPageCourse(id: "page-local-row-0", name: "课程" + code, code: code, creditsText: credits,
        module: module, studyStatus: status, suggestedTerm: term, category: "必修", hoursText: "32", scoreText: nil, assessment: "考试")
}
let done = planCourse("A", status: "已通过", credits: "2.5")
let pending = planCourse("B", status: "未完成", credits: "待定")
let studying = planCourse("C", status: "重修中", credits: "0")
let failed = planCourse("D", status: "未通过", credits: "3学分", module: "专业")
expect(done.status == .completed && pending.status == .pending && failed.status == .failed, "negative states do not become passed")
expect(studying.status == .inProgress && studying.credits == 0, "explicit zero credits and in-progress status")
expect(pending.credits == nil, "unknown credits are not zero")
let noState = planCourse("E", status: nil, credits: "1")
expect(noState.status == .unknown, "missing completion does not imply passed")
let merged = AcademicPlanPresentation.merge([done, pending], [studying, planCourse("A", status: "已完成", credits: "3")])
expect(merged.count == 3 && Set(merged.map(\.id)).count == 3, "pagination merges and gives unique row IDs")
expect(merged.first?.credits == 3, "new page updates an existing course")
let grouped = AcademicPlanPresentation.groups([done,pending,studying,failed], query: "", status: nil, grouping: .module)
expect(grouped.count == 2 && grouped.first(where: { $0.title == "基础" })?.unknownCredits == 1,
       "module summaries retain missing-credit counts independently of locale collation")
expect(AcademicPlanPresentation.groups([done,pending], query: "B", status: .pending, grouping: .term).first?.courses.count == 1,
       "course search and status filter intersect")
var savedPlan = page; savedPlan.planID = "SYNTH-PLAN-A"; savedPlan.courses = merged
let cacheRoot = FileManager.default.temporaryDirectory.appendingPathComponent("academic-cache-" + UUID().uuidString, isDirectory: true)
var planCache = AcademicPlanCacheStore(account: "SYNTH-A", planID: "SYNTH-PLAN-A"); planCache.directory = cacheRoot
try planCache.save(savedPlan)
expect(planCache.load()?.courses == merged, "course details survive disk round-trip")
var otherAccount = AcademicPlanCacheStore(account: "SYNTH-B", planID: "SYNTH-PLAN-A"); otherAccount.directory = cacheRoot
var otherPlan = AcademicPlanCacheStore(account: "SYNTH-A", planID: "SYNTH-PLAN-B"); otherPlan.directory = cacheRoot
expect(otherAccount.load() == nil && otherPlan.load() == nil, "account and plan cache isolation")
rejects("cannot bind another account") { try otherAccount.save(savedPlan) }
try planCache.clear()
expect(planCache.load() == nil, "clear removes only this plan snapshot")
try FileManager.default.removeItem(at: cacheRoot)
print("Academic plan browsing: status, credits, filtering, page merge and isolated persistent cache passed")


let personalProgram = try PersonalAcademicProgramParser.program(["PYFADM": "SYNTH-P", "PYFAMC": "合成个人方案", "ZSYQXF": "154", "XDLXDM_DISPLAY": "主修"])
let programGroups: [[String: Any]] = [
    ["PYFADM":"SYNTH-P", "KZH":"a", "FKZH":"-1", "KZM":"合成平台", "KZLXDM":"02", "ZSXDXF":"48", "ZSWCKZS":"2"],
    ["PYFADM":"SYNTH-P", "KZH":"b", "FKZH":"a", "KZM":"合成必过课组", "KZLXDM":"01", "ZSXDXF":"24", "SFBG":"1", "GGKZLY":"02", "ISTKZ":"1"],
    ["PYFADM":"SYNTH-P", "KZH":"c", "FKZH":"a", "KZM":"合成继承课组", "KZLXDM":"01", "GGKZLY":"03", "ISTKZ":"1"]]
let programTree = try PersonalAcademicProgramParser.tree(program: personalProgram, groups: programGroups)
precondition(programTree.nodes.count == 4 && programTree.children(of: "a").map(\.id) == ["b", "c"])
precondition(programTree.nodes[2].mustPass && programTree.nodes[2].referenced && programTree.nodes[3].inherited)
precondition(programTree.nodes[3].minimumCredits == nil && programTree.nodes[1].minimumGroups == "2")
let fullLayout = AcademicProgramLayout(tree: programTree, collapsed: [], query: "")
precondition(fullLayout.columns == 3 && fullLayout.items.count == 4 && fullLayout.height == 252)
precondition(Set(fullLayout.items.filter { $0.depth == 2 }.map(\.y)).count == 2)
let foldedLayout = AcademicProgramLayout(tree: programTree, collapsed: ["a"], query: "")
precondition(foldedLayout.items.count == 2 && foldedLayout.columns == 2)
let searchLayout = AcademicProgramLayout(tree: programTree, collapsed: ["a"], query: "必过")
precondition(Set(searchLayout.items.map(\.id)) == ["SYNTH-P", "a", "b"])
precondition(AcademicProgramLayout(tree: programTree, collapsed: [], query: "不存在").items.isEmpty)
for groups in [programGroups + [programGroups[0]],
               [["PYFADM":"SYNTH-P", "KZH":"a", "FKZH":"a", "KZM":"循环"]],
               [["PYFADM":"SYNTH-P", "KZH":"a", "FKZH":"missing", "KZM":"缺少父节点"]],
               [["PYFADM":"OTHER", "KZH":"a", "FKZH":"-1", "KZM":"其他方案"]]] {
    do { _ = try PersonalAcademicProgramParser.tree(program: personalProgram, groups: groups); preconditionFailure("Invalid graph must fail") } catch { }
}
let directCourse = try PersonalAcademicProgramParser.course(["KCH":"SYNTH-C", "KCM":"合成课程", "XF":"2.5", "NEWXS":"48", "KCXZDM_DISPLAY":"必修", "XDXQ":"1,2"], index: 0)
precondition(directCourse.creditsText == "2.5" && directCourse.hoursText == "48" && directCourse.studyStatus == nil)
print("Personal program diagram: real parent hierarchy, requirements, inherited/reference marks, collapse/search layout and course parser passed")

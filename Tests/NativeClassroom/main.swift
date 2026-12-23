import Foundation

func decodeDocument(_ json: String) throws -> NativeServiceDocument {
    try JSONDecoder().decode(NativeServiceDocument.self, from: Data(json.utf8))
}

func decodeTable(_ json: String) throws -> NativeServiceDocument.Table {
    try JSONDecoder().decode(NativeServiceDocument.Table.self, from: Data(json.utf8))
}

func tableFromRows(title: String = "空闲教室", headers: [String] = ["教室名称", "空闲时间"],
                   rows: [[String]], loading: Bool? = nil, emptyMessage: String? = nil) throws -> NativeServiceDocument.Table {
    var raw: [String: Any] = ["id": "t0", "title": title, "headers": headers, "rows": rows, "truncated": false]
    if let loading { raw["loading"] = loading }
    if let emptyMessage { raw["emptyMessage"] = emptyMessage }
    return try JSONDecoder().decode(NativeServiceDocument.Table.self, from: JSONSerialization.data(withJSONObject: raw))
}

func pageDocument(rows: [[String]], loading: Bool = false, notices: [String] = ["1-10 总记录数 20"],
                  actionTitle: String = "下一页", emptyMessage: String? = nil) throws -> NativeServiceDocument {
    var table: [String: Any] = ["id": "t0", "title": "空闲教室", "headers": ["教室名称", "空闲时间"],
                                "rows": rows, "truncated": false, "loading": loading]
    if let emptyMessage { table["emptyMessage"] = emptyMessage }
    let raw: [String: Any] = ["token": UUID().uuidString, "title": "空闲教室", "fields": [],
                              "actions": [["id": "p0", "title": actionTitle, "context": "", "query": true]],
                              "tables": [table], "notices": notices, "needsWeb": false]
    return try JSONDecoder().decode(NativeServiceDocument.self, from: JSONSerialization.data(withJSONObject: raw))
}

// A document decoded from the pre-existing bridge output keeps working without the new optional fields.
let legacy = try decodeDocument("""
{"token":"t","title":"空闲教室","fields":[],"actions":[],"tables":[{"id":"t0","title":"空闲教室","headers":["教室名称","空闲时间"],"rows":[["合成北区一号楼 A101","08:30-10:10"]],"truncated":false}],"notices":[],"needsWeb":false}
""")
precondition(legacy.tables.count == 1)
let legacyTable = legacy.tables[0]
precondition(legacyTable.loading == nil && legacyTable.emptyMessage == nil)
precondition(legacyTable.state == .results && legacyTable.dataRows.count == 1)
precondition(legacyTable.supportsRoomFilter)

// The school placeholder row is "not queried yet", never a free room or an empty result.
let unqueried = try decodeTable("""
{"id":"t0","title":"空闲教室","headers":["教室名称","空闲时间"],"rows":[["尚未查询","未知"]],"truncated":false}
""")
precondition(unqueried.state == .unqueried)
precondition(unqueried.dataRows.isEmpty)
precondition(unqueried.filteredRows(matching: "").isEmpty)
precondition(unqueried.filteredRows(matching: "A101").isEmpty)

let unqueriedChoice = try decodeTable("""
{"id":"t0","title":"空闲教室","headers":["教室名称","空闲时间"],"rows":[["请先选择查询条件","未知"]],"truncated":false}
""")
precondition(unqueriedChoice.state == .unqueried && unqueriedChoice.dataRows.isEmpty)

let unqueriedMessage = try decodeTable("""
{"id":"t0","title":"空闲教室","headers":["教室名称","空闲时间"],"rows":[],"truncated":false,"loading":false,"emptyMessage":"请先选择查询条件"}
""")
precondition(unqueriedMessage.state == .unqueried)

// A rendered empty row or jqx empty cell is a current-page empty result carrying the school's wording.
let emptyRow = try decodeTable("""
{"id":"t0","title":"空闲教室","headers":["教室名称","空闲时间"],"rows":[["暂无数据","未知"]],"truncated":false}
""")
precondition(emptyRow.state == .empty(message: "暂无数据"))
precondition(emptyRow.dataRows.isEmpty)
precondition(emptyRow.filteredRows(matching: "A101").isEmpty)

for phrase in ["暂无空闲教室", "没有查询到数据", "未找到符合条件的教室", "无匹配结果"] {
    let table = try decodeTable("""
    {"id":"t0","title":"空闲教室","headers":["教室名称","空闲时间"],"rows":[["\(phrase)","未知"]],"truncated":false}
    """)
    precondition(table.state == .empty(message: phrase), "unrecognized empty wording: " + phrase)
    precondition(table.dataRows.isEmpty)
}

let partialUnknown = try decodeTable("""
{"id":"t0","title":"空闲教室","headers":["教室名称","空闲时间"],"rows":[["合成北区一号楼 A101","暂无"]],"truncated":false}
""")
precondition(partialUnknown.state == .results && partialUnknown.dataRows.count == 1)

let emptyCell = try decodeTable("""
{"id":"t0","title":"空闲教室","headers":["教室名称","空闲时间"],"rows":[],"truncated":false,"loading":false,"emptyMessage":"没有查询到数据"}
""")
precondition(emptyCell.state == .empty(message: "没有查询到数据"))
precondition(emptyCell.emptyMessage == "没有查询到数据")

// Zero visible rows without any school wording is still an empty result, distinct from unqueried.
let silentEmpty = try decodeTable("""
{"id":"t0","title":"空闲教室","headers":["教室名称","空闲时间"],"rows":[],"truncated":false,"loading":false,"emptyMessage":null}
""")
precondition(silentEmpty.state == .empty(message: nil))
precondition(silentEmpty.state != .unqueried)
precondition(silentEmpty.dataRows.isEmpty && silentEmpty.filteredRows(matching: "").isEmpty)

// While the school is loading, stale rendered rows never become current-page results.
let loading = try decodeTable("""
{"id":"t0","title":"空闲教室","headers":["教室名称","空闲时间"],"rows":[["合成北区一号楼 A101","08:30-10:10"]],"truncated":false,"loading":true,"emptyMessage":null}
""")
precondition(loading.state == .loading)
precondition(loading.filteredRows(matching: "") == [])
precondition(loading.filteredRows(matching: "A101") == [])

let loadingWithEmptyText = try decodeTable("""
{"id":"t0","title":"空闲教室","headers":["教室名称","空闲时间"],"rows":[],"truncated":false,"loading":true,"emptyMessage":"暂无数据"}
""")
precondition(loadingWithEmptyText.state == .loading)

// Current-page filtering folds case, width and whitespace and requires every term.
let pageOne = try decodeTable("""
{"id":"t0","title":"Synthetic EMAP classroom","headers":["教室名称","空闲时间"],"rows":[["合成北区一号楼 A101","08:30-10:10"],["合成北区一号楼 Ａ１０２","10:30-12:10"],["合成南区二号楼 C301","14:00-15:40"]],"truncated":false,"loading":false,"emptyMessage":null}
""")
precondition(pageOne.state == .results && pageOne.dataRows.count == 3)
precondition(pageOne.filteredRows(matching: "").count == 3)
precondition(pageOne.filteredRows(matching: "   ").count == 3)
precondition(pageOne.filteredRows(matching: "北区").count == 2)
precondition(pageOne.filteredRows(matching: "一号楼").count == 2)
precondition(pageOne.filteredRows(matching: "北区　ａ１０２") == [["合成北区一号楼 Ａ１０２", "10:30-12:10"]])
precondition(pageOne.filteredRows(matching: "北区 a101") == [["合成北区一号楼 A101", "08:30-10:10"]])
precondition(pageOne.filteredRows(matching: "北区 08:30") == [["合成北区一号楼 A101", "08:30-10:10"]])
precondition(pageOne.filteredRows(matching: "东区").isEmpty)
precondition(pageOne.filteredRows(matching: "东区").isEmpty && pageOne.state == .results && pageOne.dataRows.count == 3)

// A later page only searches its own rows; old rooms never leak into the new page.
let pageTwo = try decodeTable("""
{"id":"t0","title":"Synthetic EMAP classroom","headers":["教室名称","空闲时间"],"rows":[["合成北区三号楼 B201","08:30-10:10"],["合成南区四号楼 D401","10:30-12:10"]],"truncated":false,"loading":false,"emptyMessage":null}
""")
precondition(pageTwo.state == .results && pageTwo.dataRows.count == 2)
precondition(pageTwo.filteredRows(matching: "A101").isEmpty)
precondition(pageTwo.filteredRows(matching: "B201").count == 1)
precondition(pageTwo.filteredRows(matching: "北区").map { $0.first } == ["合成北区三号楼 B201"])

// Placeholder rows never inflate the current-page result count, even if rendered next to real rooms.
let mixed = try decodeTable("""
{"id":"t0","title":"空闲教室","headers":["教室名称","空闲时间"],"rows":[["尚未查询","未知"],["合成北区一号楼 A101","08:30-10:10"],["暂无数据","未知"]],"truncated":false}
""")
precondition(mixed.state == .results)
precondition(mixed.dataRows == [["合成北区一号楼 A101", "08:30-10:10"]])
precondition(mixed.dataRows.count == 1)
precondition(mixed.filteredRows(matching: "A101").count == 1)
precondition(mixed.filteredRows(matching: "尚未查询").isEmpty)

// Room filtering applies only to classroom-like tables and never to phone directories.
let phone = try decodeTable("""
{"id":"t0","title":"办公联系方式","headers":["部门名称","办公室名称","办公电话","办公地址"],"rows":[["合成部门","合成办公室","00000000","合成地址"]],"truncated":false}
""")
precondition(!phone.supportsRoomFilter && phone.state == .results && phone.dataRows.count == 1)
let titleOnly = try decodeTable("""
{"id":"t0","title":"空闲教室","headers":["名称","时间"],"rows":[["合成A101","08:30-10:10"]],"truncated":false}
""")
precondition(titleOnly.supportsRoomFilter)
let headersOnly = try decodeTable("""
{"id":"t0","title":"查询结果","headers":["教学楼","教室号","时间"],"rows":[["合成北区一号楼","A101","08:30-10:10"]],"truncated":false}
""")
precondition(headersOnly.supportsRoomFilter && headersOnly.filteredRows(matching: "北区 a101").count == 1)
let genericSchedule = try decodeTable("""
{"id":"t0","title":"考试查询","headers":["课程","教室","时间"],"rows":[["合成课程","合成教室","08:30-10:10"]],"truncated":false}
""")
precondition(!genericSchedule.supportsRoomFilter && genericSchedule.state == .results)

// Classroom-only counterexamples: negated availability wording is an empty page, never a room row.
for phrase in ["没有空闲教室", "当前没有空闲教室", "无空闲教室", "暂时无空闲教室",
               "没有空余教室", "无可用教室", "没有任何可用教室", "未发现可选教室"] {
    let table = try tableFromRows(rows: [[phrase, "未知"]])
    precondition(table.state == .empty(message: phrase), "classroom negative wording must stay empty: " + phrase)
    precondition(table.dataRows.isEmpty && table.filteredRows(matching: "").isEmpty)
}

// “无”开头的正常场地名和带真实数据的行不能被误判成占位内容。
for room in ["无障碍教室", "无尘教室", "无线网络教室"] {
    let row = [room, "08:30-10:10"]
    let table = try tableFromRows(rows: [row])
    precondition(table.state == .results && table.dataRows == [row], "normal room name misclassified: " + room)
    precondition(table.filteredRows(matching: room) == [row])
    let partial = try tableFromRows(rows: [[room, "未知"], ["合成北区一号楼 A101", "--"]])
    precondition(partial.state == .results && partial.dataRows.count == 2)
}
let actualRoomWithUnknownTime = try tableFromRows(rows: [["合成北区一号楼 A101", "未知"]])
precondition(actualRoomWithUnknownTime.state == .results &&
             actualRoomWithUnknownTime.filteredRows(matching: "A101").count == 1)

// Unknown/--/未提供-only rows are placeholders only when the table is a classroom availability table.
for placeholders in [[["--", "--"]], [["未知", "未知"]], [["未提供", "未提供"]], [["-", "—", "--"]]] {
    let table = try tableFromRows(rows: placeholders)
    precondition(table.state == .placeholder, "classroom placeholder row must not be results: \(placeholders)")
    precondition(table.dataRows.isEmpty && table.filteredRows(matching: "").isEmpty)
    precondition(table.filteredRows(matching: "A101").isEmpty)
}
let companionEmptyCell = try tableFromRows(rows: [], loading: false, emptyMessage: "--")
precondition(companionEmptyCell.state == .placeholder && companionEmptyCell.dataRows.isEmpty)
let officePlaceholder = try tableFromRows(title: "办公联系方式", headers: ["部门名称", "办公室名称", "办公电话", "办公地址"],
                                          rows: [["未知", "--", "-", "未提供"]])
precondition(officePlaceholder.state == .results && officePlaceholder.dataRows.count == 1,
             "non-classroom tables keep their existing rules")
let officeUnqueried = try tableFromRows(title: "办公联系方式", headers: ["部门名称", "办公室名称", "办公电话", "办公地址"],
                                        rows: [["尚未查询", "未知"]])
precondition(officeUnqueried.state == .unqueried && officeUnqueried.dataRows.isEmpty,
             "existing non-classroom unqueried/companion rule is preserved")
let mixedPlaceholderRows = try tableFromRows(rows: [["--", "未知"], ["合成北区一号楼 A101", "08:30-10:10"], ["没有空闲教室", "未知"]])
precondition(mixedPlaceholderRows.state == .results &&
             mixedPlaceholderRows.dataRows == [["合成北区一号楼 A101", "08:30-10:10"]])
precondition(mixedPlaceholderRows.filteredRows(matching: "A101").count == 1)
precondition(mixedPlaceholderRows.filteredRows(matching: "未知").isEmpty)

// Delayed paging is confirmed only by two stable, non-loading reads of changed page data.
let pageA = try pageDocument(rows: [["合成北区一号楼 A101", "08:30-10:10"]])
let pageB = try pageDocument(rows: [["合成北区三号楼 B201", "10:30-12:10"]], notices: ["11-20 总记录数 20"])
let loadingPageB = try pageDocument(rows: [["合成北区三号楼 B201", "10:30-12:10"]], loading: true)
let emptyPage = try pageDocument(rows: [], emptyMessage: "没有空闲教室")
var pagingGate = NativeServicePagingGate(baseline: pageA)
precondition(pagingGate.evaluate(pageA) == .waiting)
precondition(pagingGate.evaluate(pageB) == .waiting)
precondition(pagingGate.evaluate(pageA) == .waiting, "a transient changed read must revert without confirmation")
precondition(pagingGate.evaluate(loadingPageB) == .waiting, "loading rows never confirm")
precondition(pagingGate.evaluate(pageB) == .waiting)
precondition(pagingGate.evaluate(pageB) == .confirmed)
precondition(pagingGate.reads == 6)

let noticeOnly = try pageDocument(rows: [["合成北区一号楼 A101", "08:30-10:10"]],
                                  notices: ["加载中", "正在读取下一页"], actionTitle: "末页")
let numberChanged = NativeServiceDocument(token: "later", title: pageA.title,
    fields: [.init(id: "page", label: "页码", key: "page", kind: "number", value: "2", required: false,
                   readOnly: false, options: [], expanded: nil, multiple: nil, search: nil,
                   hint: nil, commit: "page", queryField: nil)],
    actions: [], tables: pageA.tables, notices: [], needsWeb: false, requiresWebsite: nil, draftIdentity: nil)
pagingGate = NativeServicePagingGate(baseline: pageA)
for _ in 0..<3 { precondition(pagingGate.evaluate(numberChanged) == .waiting, "A pager may advance before its rows arrive") }
pagingGate = NativeServicePagingGate(baseline: pageA)
for _ in 0..<3 { precondition(pagingGate.evaluate(noticeOnly) == .waiting, "notice/action changes alone do not confirm a page") }
pagingGate = NativeServicePagingGate(baseline: pageA)
precondition(pagingGate.evaluate(emptyPage) == .waiting)
precondition(pagingGate.evaluate(emptyPage) == .confirmed, "a stable school-confirmed empty page is a valid new page")

// Waiting is finite: no change or permanent loading both end in timedOut at the read budget.
pagingGate = NativeServicePagingGate(baseline: pageA)
for _ in 0..<(NativeServicePagingGate.maximumReads - 1) {
    precondition(pagingGate.evaluate(pageA) == .waiting)
}
precondition(pagingGate.evaluate(pageA) == .timedOut)
precondition(pagingGate.reads == NativeServicePagingGate.maximumReads)
precondition(pagingGate.evaluate(pageB) == .timedOut && pagingGate.reads == NativeServicePagingGate.maximumReads)
pagingGate = NativeServicePagingGate(baseline: pageA)
for _ in 0..<(NativeServicePagingGate.maximumReads - 1) {
    precondition(pagingGate.evaluate(loadingPageB) == .waiting)
}
precondition(pagingGate.evaluate(loadingPageB) == .timedOut)

// The business page keeps explicit current-page wording, local filter reset and existing confirmation guards.
let root = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
let viewSource = try String(contentsOf: root.appendingPathComponent("NEU-Lumen/Features/Services/NativeServiceDocumentView.swift"), encoding: .utf8)
for required in [
    "筛选当前页的楼栋或教室号",
    "学校当前页读取到",
    "筛选仅作用于当前页",
    "尚未加载查询结果，请先选择条件并查询。",
    "当前页只有占位内容，无法确认教室或空闲时间；未作为查询结果，请以学校原页为准。",
    "学校当前页未返回结果",
    "当前页仅读取前 200 条，未读取的行不作推断。",
    "正在等待学校返回新页，当前仍显示上一页…",
    "尚未确认学校已返回新页，仍显示上一页。可稍后重新读取或打开学校原页；不会重复点击翻页。",
    "NativeServicePagingGate(baseline: original)",
    "gate.reads < NativeServicePagingGate.maximumReads",
    "try await Task.sleep(for: .milliseconds(NativeServicePagingGate.pollIntervalMilliseconds))",
    "pagingTask?.cancel()",
    "request == token",
    "table.filteredRows(matching: query)",
    "tableQueries[table.id] = nil",
    "tableQueries = [:]",
    "session.requestEpoch == epoch",
    "contentWorld: Self.world",
    "service.owns(host: host)",
    "pendingAction = action"
] {
    precondition(viewSource.contains(required), "missing view contract: " + required)
}
for forbidden in ["所有教室均", "全部教室空闲", "已自动为你查询", "DemoData"] {
    precondition(!viewSource.contains(forbidden), "unexpected claim in view: " + forbidden)
}
if let pagingStart = viewSource.range(of: "private func activatePaging"),
   let pagingEnd = viewSource.range(of: "private func openWebsite", range: pagingStart.upperBound..<viewSource.endIndex) {
    let pagingSource = String(viewSource[pagingStart.lowerBound..<pagingEnd.lowerBound])
    precondition(pagingSource.components(separatedBy: "execute(command: \"act\"").count == 2,
                 "paging activates the school control exactly once and only polls reads afterwards")
    precondition(!pagingSource.contains("await activate(") && !pagingSource.contains("el.click"),
                 "paging timeout must never replay the click")
} else {
    preconditionFailure("missing paging activation implementation")
}

print("Native classroom: placeholder/no-result counterexamples, normal room names, current-page filters, finite delayed-paging gate and cancellation contracts passed")

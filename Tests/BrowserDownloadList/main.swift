import Foundation

typealias Section = BrowserDownloadList.Section
typealias Row = BrowserDownloadList.Row
typealias Group = (section: Section, rows: [Row])

func record(_ n: Int, _ name: String, _ state: BrowserDownloadRecord.State, at seconds: Int) throws -> BrowserDownloadRecord {
    let value: [String: Any] = [
        "id": String(format: "00000000-0000-0000-0000-%012d", n), "filename": name, "state": state.rawValue,
        "kind": "original", "receivedBytes": 0, "createdAt": seconds
    ]
    let data = try JSONSerialization.data(withJSONObject: value)
    return try JSONDecoder().decode(BrowserDownloadRecord.self, from: data)
}

func sections(_ records: [BrowserDownloadRecord], query: String? = nil, type: String = "全部",
              byName: Bool = false, error: Bool = false) -> [Group] {
    BrowserDownloadList.sections(in: Dictionary(uniqueKeysWithValues: records.map { ($0.id, $0) }),
                                 searchText: query, fileType: type, sortByName: byName, hasStorageError: error)
}

func expect(_ actual: [Group], _ expected: [Group], _ note: String) {
    guard actual.count == expected.count,
          zip(actual, expected).allSatisfy({ $0.section == $1.section && $0.rows == $1.rows }) else {
        fatalError("\(note): got \(actual), expected \(expected)")
    }
}

let help: Group = (.info, [.help])
let a = try record(1, "讲义 10.PDF", .completed, at: 100)
let b = try record(2, "讲义 2.pdf", .completed, at: 200)
let c = try record(3, "讲义 2.pdf", .completed, at: 200)
let d = try record(4, "讲义 2.pdf", .completed, at: 250)
let e = try record(5, "笔记.txt", .downloading, at: 50)
let f = try record(6, "a.jpg", .failed, at: 60)
let g = try record(7, "b.heic", .cancelled, at: 70)
let h = try record(8, "c.webp", .interrupted, at: 80)
let i = try record(9, "0.pdf", .completed, at: 10)
let all = [a, b, c, d, e, f, g, h, i]

expect(sections([]), [(.status, [.empty]), help], "empty")
expect(sections([], query: "x", error: true), [(.status, [.storage, .empty]), help], "empty with storage error")
expect(sections(all, query: "  missing\n"), [(.status, [.noResults]), help], "no search matches")
expect(sections([a], type: "图片", error: true), [(.status, [.storage, .noResults]), help], "no type matches")
let full: [Group] = [
    (.downloading, [.download(e.id)]), (.completed, [d, b, c, a, i].map { .download($0.id) }),
    (.incomplete, [h, g, f].map { .download($0.id) }), help
]
expect(sections(all), full, "state groups; newest first; stable ID tie-break")
expect(sections(Array(all.reversed()), query: " \n\t"), full, "input order and whitespace cannot change the list")
expect(sections([a], error: true), [(.status, [.storage]), (.completed, [.download(a.id)]), help], "storage warning with records")
expect(sections(all, query: "  PdF\n", type: "PDF", byName: true),
       [(.completed, [i, d, b, c, a].map { .download($0.id) }), help], "trimmed case-insensitive search and numeric names")

let categories = [
    ("PDF", ["A.PDF"]),
    ("图片", ["a.png", "b.JPG", "c.JpEg", "d.gif", "e.heic", "f.webp", "g.tiff"]),
    ("文档", ["a.doc", "b.Docx", "c.xls", "d.xlsx", "e.ppt", "f.PPTX", "g.csv", "h.txt", "i.md"]),
    ("其他", ["readme", "a.svg", "b.tif", "c.pdf.zip"])
]
var files: [BrowserDownloadRecord] = []
var buckets: [(String, [Row])] = []
for (category, names) in categories {
    var bucket: [Row] = []
    for name in names {
        let file = try record(20 + files.count, name, .completed, at: 500)
        files.append(file)
        bucket.append(.download(file.id))
    }
    buckets.append((category, bucket))
}
for (category, rows) in buckets {
    expect(sections(files, type: category), [(.completed, rows), help], "category " + category)
}
print("Browser download list: status, grouping, ordering, search and category contracts passed.")

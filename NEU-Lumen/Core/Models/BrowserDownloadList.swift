import Foundation

/// Computes stable section and row identifiers for the downloads screen, without UIKit or account storage.
enum BrowserDownloadList {
    enum Section: String, Hashable {
        case status = "", downloading = "正在下载", completed = "已完成", incomplete = "未完成", info = "文件存储"
    }

    enum Row: Hashable {
        case download(UUID), storage, empty, noResults, help
    }

    static func sections(in records: [UUID: BrowserDownloadRecord], searchText: String?, fileType: String,
                         sortByName: Bool, hasStorageError: Bool) -> [(section: Section, rows: [Row])] {
        let query = (searchText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let visible = records.values.filter { record in
            (query.isEmpty || record.filename.localizedStandardContains(query)) &&
                (fileType == "全部" || category(record.filename) == fileType)
        }.sorted {
            if sortByName {
                let order = $0.filename.localizedStandardCompare($1.filename)
                if order != .orderedSame { return order == .orderedAscending }
            }
            if $0.createdAt != $1.createdAt { return $0.createdAt > $1.createdAt }
            return $0.id.uuidString < $1.id.uuidString
        }
        var result: [(section: Section, rows: [Row])] = []
        var messages: [Row] = hasStorageError ? [.storage] : []
        if records.isEmpty { messages.append(.empty) }
        else if visible.isEmpty { messages.append(.noResults) }
        if !messages.isEmpty { result.append((.status, messages)) }
        let groups: [(Section, [BrowserDownloadRecord.State])] = [
            (.downloading, [.downloading]), (.completed, [.completed]), (.incomplete, [.failed, .cancelled, .interrupted])
        ]
        for (section, states) in groups {
            let rows = visible.filter { states.contains($0.state) }.map { Row.download($0.id) }
            if !rows.isEmpty { result.append((section, rows)) }
        }
        result.append((.info, [.help]))
        return result
    }

    private static func category(_ name: String) -> String {
        switch (name as NSString).pathExtension.lowercased() {
        case "pdf": "PDF"
        case "png", "jpg", "jpeg", "gif", "heic", "webp", "tiff": "图片"
        case "doc", "docx", "xls", "xlsx", "ppt", "pptx", "csv", "txt", "md": "文档"
        default: "其他"
        }
    }
}

import Foundation

/// The selector publishes calendar days. Only the student's booked sessions publish a clock.
enum MathExamPortal {
    static let home = URL(string: "http://mathe.neu.edu.cn:8080/")!
    static let destination = "math-exams"
    static let route = URL(string: "neulumen://activity/math-exams")!

    enum Page: String { case selection, booked }
    enum Kind: String {
        case first = "可选首日"
        case last = "可选末日"
        case booked = "已约考试"
        var includesTime: Bool { self == .booked }
    }

    struct Event: Equatable, Identifiable {
        let kind: Kind
        let title: String
        let date: Date
        let place: String
        var id: String { "\(kind.rawValue)|\(Int(date.timeIntervalSince1970))|\(title)" }

        /// These are editable local defaults, not portal opening times.
        func suggestedFire(now: Date) -> Date? {
            let latest = kind.includesTime ? date : date.addingTimeInterval(24 * 3600)
            let preferred = date.addingTimeInterval(kind.includesTime ? -3600 : 8 * 3600)
            let nextMinute = Date(timeIntervalSince1970: (floor(now.timeIntervalSince1970 / 60) + 1) * 60)
            let suggestion = max(nextMinute, preferred)
            return suggestion < latest ? suggestion : nil
        }
    }

    static func isSchoolSite(_ url: URL) -> Bool {
        ["http", "https"].contains(url.scheme?.lowercased() ?? "") &&
            url.host?.lowercased() == "mathe.neu.edu.cn" && url.port == 8080 &&
            url.user == nil && url.password == nil
    }

    static func page(_ url: URL) -> Page? {
        guard isSchoolSite(url) else { return nil }
        switch url.path {
        case "/main/xkxt", "/main/xkxt/chooseExam": return .selection
        case "/main/xkxt/ViewExam": return .booked
        default: return nil
        }
    }

    static func events(_ rows: [[String: String]], on page: Page) -> [Event] {
        var result: [Event] = []
        var seen = Set<String>()
        func add(_ item: Event) {
            if seen.insert(item.id).inserted { result.append(item) }
        }
        for row in rows.prefix(50) {
            let label = (row["title"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let title = label.isEmpty ? "数学机考" : String(label.prefix(100))
            switch page {
            case .selection:
                guard let first = date(row["first"]), let last = date(row["last"]), first <= last else { continue }
                add(.init(kind: .first, title: title, date: first, place: ""))
                add(.init(kind: .last, title: title, date: last, place: ""))
            case .booked:
                guard let start = row["start"], let end = row["end"],
                      let from = date(row["day"], clock: start), let to = date(row["day"], clock: end),
                      from < to else { continue }
                add(.init(kind: .booked, title: title, date: from, place: String((row["place"] ?? "").prefix(100))))
            }
        }
        return result
    }

    private static func date(_ day: String?, clock: String = "00:00") -> Date? {
        guard let day, day.range(of: #"^20[0-9]{2}-[0-9]{1,2}-[0-9]{1,2}$"#, options: .regularExpression) != nil,
              clock.range(of: #"^[0-9]{1,2}:[0-9]{2}(:[0-9]{2})?$"#, options: .regularExpression) != nil else { return nil }
        let parts = day.split(separator: "-").compactMap { Int($0) }
        let time = clock.split(separator: ":").compactMap { Int($0) }
        guard parts.count == 3, time.count >= 2 else { return nil }
        let fields = DateComponents(year: parts[0], month: parts[1], day: parts[2],
                                    hour: time[0], minute: time[1], second: time.count == 3 ? time[2] : 0)
        let calendar = CampusReminderPolicy.calendar
        guard fields.isValidDate(in: calendar) else { return nil }
        return calendar.date(from: fields)
    }

    // Executed on demand, in an isolated content world in the main frame. No login
    // fields, site storage, cookies, requests or clicks are involved in extraction.
    static let readVisible = #"""
    if (window !== window.top || location.origin + location.pathname !== expectedPage ||
        document.querySelector('input[type=password]')) return [];
    const visible = el => el && el.getClientRects().length > 0 && getComputedStyle(el).visibility === 'visible';
    const text = el => visible(el) ? (el.innerText || '').replace(/\s+/g, ' ').trim() : '';
    const nodes = (selector, root = document) => [...root.querySelectorAll(selector)].filter(visible);
    const rows = [];
    if (mode === 'selection') {
      const label = nodes('.mu-input,.mu-select,[role=combobox]').find(el => /科目\s*\/\s*考试/.test(text(el)));
      const title = text(label).replace(/科目\s*\/\s*考试/g, '').replace(/arrow_drop_down|keyboard_arrow_down/g, '').trim();
      for (const alert of nodes('.mu-alert,[role=alert],.mu-alert-content')) {
        const match = text(alert).match(/该考试可选开始日期为\s*[:：]\s*(20\d\d-\d{1,2}-\d{1,2})(?:\s*周[一二三四五六日天])?\s*[,，]\s*结束日期为\s*[:：]\s*(20\d\d-\d{1,2}-\d{1,2})/);
        if (match) rows.push({title: title.slice(0,100), first: match[1], last: match[2]});
      }
    } else if (mode === 'booked') {
      function session(title, place, value) {
        const m = value.match(/(20\d\d-\d{1,2}-\d{1,2})\s+(\d{1,2}:\d\d(?::\d\d)?)\s*[-–—~至]\s*(\d{1,2}:\d\d(?::\d\d)?)/);
        if (m) rows.push({title: title.slice(0,100), place: place.slice(0,100), day: m[1], start: m[2], end: m[3]});
      }
      for (const tr of nodes('tbody tr')) {
        const cells = nodes('td', tr).map(text);
        if (cells.length >= 4 && !cells.some(s => s.includes('已过期'))) {
          session([cells[0], cells[1]].filter(Boolean).join(' · '), cells[2], cells[3]);
        }
      }
      for (const time of nodes('.mu-item-sub-title,.mu-list-item-sub-title,.mu-item-subtitle')) {
        if (!/^时间\s*[:：]/.test(text(time))) continue;
        for (let parent = time.parentElement, depth = 0; parent && depth < 10; parent = parent.parentElement, depth++) {
          const fields = nodes('.mu-item-sub-title,.mu-list-item-sub-title,.mu-item-subtitle', parent).map(text);
          if (fields.filter(s => /^时间\s*[:：]/.test(s)).length > 1) break;
          const subject = fields.find(s => /^课程\s*[:：]/.test(s));
          const place = fields.find(s => /^地点\s*[:：]/.test(s));
          if (!subject || !place) continue;
          const heading = text(parent.querySelector('.mu-item-title,.mu-list-item-title'));
          const name = subject.replace(/^课程\s*[:：]\s*/, '');
          session([name, heading].filter(Boolean).join(' · '), place.replace(/^地点\s*[:：]\s*/, ''), text(time));
          break;
        }
      }
    }
    return rows.slice(0,50);
    """#
}

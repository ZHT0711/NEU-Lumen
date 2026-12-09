import Foundation

enum PaymentBillFilter: String, CaseIterable, Identifiable {
    case all = "全部", expenses = "消费", recharges = "充值"
    var id: String { rawValue }
}

enum NativePaymentPresentation {
    static func bills(_ source: [CardBill], matching query: String, filter: PaymentBillFilter) -> [CardBill] {
        let locale = Locale(identifier: "zh_CN")
        let terms = query.folding(options: [.caseInsensitive, .widthInsensitive], locale: locale)
            .split(whereSeparator: \.isWhitespace).map(String.init)
        // Most visits show all rows. Don't format amounts or normalize every merchant name until searching.
        if terms.isEmpty && filter == .all { return source }
        return source.filter { bill in
            guard filter == .all || (filter == .expenses ? bill.amount < 0 : bill.amount > 0) else { return false }
            guard !terms.isEmpty else { return true }
            let searchable = [bill.subject, bill.station, bill.timeText, String(format: "%.2f", bill.amount)]
                .joined(separator: " ").folding(options: [.caseInsensitive, .widthInsensitive], locale: locale)
            return terms.allSatisfy { searchable.contains($0) }
        }
    }

    static func currentMonth(now: Date = Date()) -> (year: Int, month: Int) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return (calendar.component(.year, from: now), calendar.component(.month, from: now))
    }
}

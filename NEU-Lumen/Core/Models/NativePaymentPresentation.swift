import Foundation

enum PaymentBillFilter: String, CaseIterable, Identifiable {
    case all = "全部", expenses = "消费", recharges = "充值"
    var id: String { rawValue }
}

/// Only request the resources needed by the visible payment segment.
/// The standalone campus card screen deliberately keeps its combined overview.
@MainActor
protocol NativePaymentReading: AnyObject, Sendable {
    func ensureLoadedForCurrentUser() async
    var hasCurrentLiveActivityAccount: Bool { get }
    var billsYear: Int { get }
    var billsMonth: Int { get }
    func loadCardBalance(force: Bool) async
    func loadNetInfo(force: Bool) async
    func loadElectric(force: Bool) async
    func loadBills(year: Int, month: Int, force: Bool) async
}

enum NativePaymentSection: Int, Hashable, Sendable {
    case account, electricity, bills

    @MainActor
    func refresh(using repo: any NativePaymentReading, force: Bool, whileVisible: @MainActor () -> Bool) async {
        guard whileVisible(), !Task.isCancelled else { return }
        await repo.ensureLoadedForCurrentUser()
        // An account/credential or segment change can occur while identity is binding.
        guard whileVisible(), repo.hasCurrentLiveActivityAccount, !Task.isCancelled else { return }
        switch self {
        case .account:
            async let card: Void = repo.loadCardBalance(force: force)
            async let net: Void = repo.loadNetInfo(force: force)
            _ = await (card, net)
        case .electricity:
            await repo.loadElectric(force: force)
        case .bills:
            await repo.loadBills(year: repo.billsYear, month: repo.billsMonth, force: force)
        }
    }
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

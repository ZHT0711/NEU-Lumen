import Foundation

func require(_ condition: Bool, _ message: String) {
    precondition(condition, message)
}

func document(prefix: String = "f", order: String = "SYNTH-ORDER-A", identity: String? = "SYNTH-DOCUMENT-A",
              amount: String = "", readOnly: Bool = false, option: String = "one") throws -> NativeServiceDocument {
    var raw: [String: Any] = [
        "token": UUID().uuidString, "title": "合成缴费表单",
        "fields": [
            ["id": prefix + "1", "key": "room", "label": "房间码", "kind": "text", "value": "", "required": true, "readOnly": false, "options": []],
            ["id": prefix + "2", "key": "amount", "label": "缴费金额", "kind": "text", "value": amount, "required": true, "readOnly": readOnly, "options": []],
            ["id": prefix + "3", "key": "channel", "label": "渠道", "kind": "select", "value": option, "required": false, "readOnly": false,
             "options": [["value": "one", "title": "学校渠道一"], ["value": "two", "title": "学校渠道二"]]]
        ],
        "actions": [], "tables": [["id": "t1", "title": "待核对订单", "headers": ["订单"], "rows": [[order]], "truncated": false]],
        "notices": [], "needsWeb": false
    ]
    if let identity { raw["draftIdentity"] = identity }
    return try JSONDecoder().decode(NativeServiceDocument.self, from: JSONSerialization.data(withJSONObject: raw))
}

let page = URL(string: "https://pay.neu.edu.cn/synthetic-payment")!
let epoch = UUID()
let original = try document()
let edits = ["f1": "1010203", "f2": "12.50", "f3": "two"]
var cache = NativeFormDraftCache()
require(cache.matchesContext(original, original), "unchanged school context can preserve local edits")
require(cache.matchesContext(original, try document(prefix: "new")), "read tokens and generated field IDs do not change the business context")
require(!cache.matchesContext(original, try document(order: "SYNTH-PROJECT-B")), "same document identity with a changed visible order or project invalidates local edits")
require(!cache.matchesContext(original, try document(amount: "99.00")), "same document identity with a changed school amount invalidates local edits")
cache.save(document: original, values: edits, url: page, epoch: epoch)
var restored = cache.take(for: try document(prefix: "new"), url: page, epoch: epoch)
require(restored == ["new1": "1010203", "new2": "12.50", "new3": "two"], "same living document restores drafts using stable field keys, not stale generated IDs")
require(cache.take(for: original, url: page, epoch: epoch).isEmpty, "draft restoration is consumed once")

for changed in [try document(order: "SYNTH-ORDER-B"), try document(identity: "SYNTH-DOCUMENT-B"),
                try document(identity: nil), try document(amount: "99.00"), try document(readOnly: true), try document(option: "two")] {
    cache.save(document: original, values: edits, url: page, epoch: epoch)
    require(cache.take(for: changed, url: page, epoch: epoch).isEmpty, "changed order/document/hidden identity/field baseline cannot receive an old amount")
}
cache.save(document: original, values: edits, url: page, epoch: epoch)
require(cache.take(for: original, url: page, epoch: UUID()).isEmpty, "new account epoch cannot receive old native drafts")
cache.save(document: original, values: edits, url: page, epoch: epoch)
require(cache.take(for: original, url: page.appendingPathComponent("other"), epoch: epoch).isEmpty, "different page cannot receive old native drafts")
cache.save(document: original, values: edits, url: page, epoch: epoch)
cache.clear()
require(cache.take(for: original, url: page, epoch: epoch).isEmpty, "navigation/logout explicitly clears drafts")
cache.save(document: try document(identity: nil), values: edits, url: page, epoch: epoch)
require(cache.take(for: try document(identity: nil), url: page, epoch: epoch).isEmpty, "unverifiable document identity cannot cache edits")
cache.save(document: original, values: ["f1": "1010203", "f3": "invalid-school-option"], url: page, epoch: epoch)
restored = cache.take(for: original, url: page, epoch: epoch)
require(restored == ["f1": "1010203"], "unknown school choices are discarded without discarding valid text edits")

let rows = [
    CardBill(time: nil, timeText: "2031-01-02 12:00", subject: "校园餐厅", amount: -12.5, fee: 0, balanceAfter: 30, station: "南湖 Campus CAFE"),
    CardBill(time: nil, timeText: "2031-01-01 09:00", subject: "自助充值", amount: 50, fee: 0, balanceAfter: 42.5, station: "圈存机"),
    CardBill(time: nil, timeText: "2031-01-01 08:00", subject: "状态查询", amount: 0, fee: 0, balanceAfter: 0, station: "")
]
require(NativePaymentPresentation.bills(rows, matching: "ＣＡＦＥ -12.50", filter: .all).map(\.subject) == ["校园餐厅"], "search normalizes full-width input and combines location/amount terms")
require(NativePaymentPresentation.bills(rows, matching: "", filter: .recharges).map(\.subject) == ["自助充值"], "recharge filter uses actual signed school amount")
require(NativePaymentPresentation.bills(rows, matching: "2031-01-02", filter: .expenses).count == 1, "selected month records remain searchable by school date text")
require(NativePaymentPresentation.bills(rows, matching: "不存在", filter: .all).isEmpty, "no matching result is explicit")
let now = ISO8601DateFormatter().date(from: "2030-12-31T16:30:00Z")!
let month = NativePaymentPresentation.currentMonth(now: now)
require(month.year == 2031 && month.month == 1, "school month changes at Shanghai midnight")
print("PASS: native payment drafts, hidden/document/order changes, identity and page isolation, one-shot restore, signed bill filtering and Shanghai month")

require(NativePaymentPresentation.bills(rows, matching: "  \n ", filter: .all) == rows, "blank query preserves all rows and their order")
require(NativePaymentPresentation.bills(rows, matching: "  ", filter: .expenses) == [rows[0]], "blank query still applies the signed filter")
require(NativePaymentPresentation.bills(rows, matching: "Campus", filter: .recharges).isEmpty, "query does not override the signed filter")

// This test-only stand-in is wired by the production PaymentReadingBinding.swift, not a test extension.
@MainActor
final class PortalRepository: Sendable {
    var calls: [String] = []
    var hasCurrentLiveActivityAccount = true
    var onIdentity: (() -> Void)?
    func ensureLoadedForCurrentUser() async { onIdentity?() }
    let billsYear = 2030, billsMonth = 12
    func loadCardBalance(force: Bool) async { calls.append("card:\(force)") }
    func loadNetInfo(force: Bool) async { calls.append("net:\(force)") }
    func loadElectric(force: Bool) async { calls.append("electric:\(force)") }
    func loadBills(year: Int, month: Int, force: Bool) async { calls.append("bills:\(year)-\(month):\(force)") }
}

@MainActor
func verifyPaymentReads() async {
    let spy = PortalRepository()
    for force in [false, true] {
        for (section, expected) in [(NativePaymentSection.account, ["card", "net"]),
                                    (.electricity, ["electric"]), (.bills, ["bills:2030-12"])] {
            spy.calls = []
            await section.refresh(using: spy, force: force, whileVisible: { true })
            require(spy.calls.sorted() == expected.map { "\($0):\(force)" },
                    "Each segment must read exactly its visible resources, preserve force and the selected month")
        }
    }
    spy.calls = []
    var current = true
    spy.onIdentity = { current = false } // change segment / account / credential while identity is being bound
    await NativePaymentSection.bills.refresh(using: spy, force: true, whileVisible: { current })
    require(spy.calls.isEmpty, "A refresh whose visible session changed while binding must never dispatch a request")
    spy.onIdentity = { preconditionFailure("Already stale work must never start preparing an account") }
    await NativePaymentSection.account.refresh(using: spy, force: false, whileVisible: { false })
    spy.onIdentity = nil
    spy.hasCurrentLiveActivityAccount = false
    await NativePaymentSection.electricity.refresh(using: spy, force: true, whileVisible: { true })
    require(spy.calls.isEmpty, "A logged-out or unbound repository must never serve private payment data")
}
await verifyPaymentReads()
print("PASS: account/electric/bill read counts are 2/1/1 for both ordinary and explicit refreshes")

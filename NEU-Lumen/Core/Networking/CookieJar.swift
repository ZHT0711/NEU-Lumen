import Foundation

/// 保留 Cookie 的域、路径、Secure 与有效期，HTTP 与 WebKit 共用会话。
final class CookieJar {
    private struct Entry {
        let cookie: HTTPCookie
        let hostOnly: Bool
    }
    private var store: [String: Entry] = [:]
    private let lock = NSLock()
    private var epoch = UUID()
    var generation: UUID { locked { epoch } }

    private func locked<T>(_ work: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return work()
    }

    /// 只在逗号后确实开始 name=value 时拆分，不截断 Expires 中的日期。
    private static let setCookieSeparator = try! NSRegularExpression(pattern: #",(?=\s*[^\s=;,]+\s*=)"#)
    static func splitSetCookie(_ raw: String) -> [String] {
        let range = NSRange(raw.startIndex..., in: raw)
        var result: [String] = []
        var start = raw.startIndex
        for match in setCookieSeparator.matches(in: raw, range: range) {
            guard let comma = Range(match.range, in: raw) else { continue }
            result.append(String(raw[start..<comma.lowerBound]).trimmingCharacters(in: .whitespaces))
            start = comma.upperBound
        }
        result.append(String(raw[start...]).trimmingCharacters(in: .whitespaces))
        return result.filter { !$0.isEmpty }
    }

    private func key(_ cookie: HTTPCookie) -> String {
        "\(cookie.domain.lowercased())|\(cookie.path)|\(cookie.name)"
    }

    @discardableResult
    func absorbRaw(_ uri: URL, _ setCookie: String?, expectedGeneration: UUID? = nil) -> Bool {
        var entries: [Entry] = []
        let raw = setCookie ?? ""
        for item in Self.splitSetCookie(raw) {
            let hostOnly = item.range(of: #";\s*domain\s*="#, options: [.regularExpression, .caseInsensitive]) == nil
            for cookie in HTTPCookie.cookies(withResponseHeaderFields: ["Set-Cookie": item], for: uri) {
                let domain = cookie.domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
                guard let host = uri.host?.lowercased(), host == domain || host.hasSuffix("." + domain) else { continue }
                entries.append(Entry(cookie: cookie, hostOnly: hostOnly))
            }
        }
        return locked {
            guard expectedGeneration == nil || expectedGeneration == epoch else { return false }
            for entry in entries { saveLocked(entry) }
            return true
        }
    }

    private func saveLocked(_ entry: Entry) {
        let cookie = entry.cookie
        let id = key(cookie)
        if cookie.value.isEmpty || (cookie.expiresDate.map { $0 <= Date() } ?? false) {
            store[id] = nil
        } else {
            store[id] = entry
        }
    }

    func absorb(_ cookies: [HTTPCookie]) {
        locked {
            for cookie in cookies { saveLocked(Entry(cookie: cookie, hostOnly: !cookie.domain.hasPrefix("."))) }
        }
    }

    func clear() { locked { store.removeAll(); epoch = UUID() } }

    /// WebKit snapshots also communicate deleted cookies after a platform logout.
    func replace(_ cookies: [HTTPCookie], matching predicate: (HTTPCookie) -> Bool) {
        locked {
            store = store.filter { !predicate($0.value.cookie) }
            for cookie in cookies where predicate(cookie) {
                guard !cookie.value.isEmpty, cookie.expiresDate.map({ $0 > Date() }) ?? true else { continue }
                store[key(cookie)] = Entry(cookie: cookie, hostOnly: !cookie.domain.hasPrefix("."))
            }
        }
    }

    func allCookies() -> [HTTPCookie] {
        locked { store.values.map(\.cookie).filter { !($0.expiresDate.map { $0 <= Date() } ?? false) } }
    }

    func headerFor(_ uri: URL, expectedGeneration: UUID? = nil) -> String? {
        guard let host = uri.host?.lowercased() else { return nil }
        let path = uri.path.isEmpty ? "/" : uri.path
        let cookies: [HTTPCookie] = locked {
            guard expectedGeneration == nil || expectedGeneration == epoch else { return [] }
            var matching: [HTTPCookie] = []
            for entry in store.values {
                let cookie = entry.cookie
                let domain = cookie.domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
                guard host == domain || (!entry.hostOnly && host.hasSuffix("." + domain)) else { continue }
                let cookiePath = cookie.path
                let exactPath = path == cookiePath
                var descendantPath = false
                if path.hasPrefix(cookiePath) {
                    if cookiePath.hasSuffix("/") {
                        descendantPath = true
                    } else {
                        let remainder = path.dropFirst(cookiePath.count)
                        descendantPath = remainder.hasPrefix("/")
                    }
                }
                guard exactPath || descendantPath else { continue }
                if cookie.isSecure && uri.scheme != "https" { continue }
                if let expires = cookie.expiresDate, expires <= Date() { continue }
                matching.append(cookie)
            }
            return matching.sorted {
                $0.path.count == $1.path.count ? $0.name < $1.name : $0.path.count > $1.path.count
            }
        }
        return cookies.isEmpty ? nil : cookies.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
    }

    func hasCookie(_ uri: URL, _ name: String) -> Bool {
        headerFor(uri)?.components(separatedBy: "; ").contains { $0.hasPrefix(name + "=") } == true
    }

    func hasWebVPNTicket() -> Bool {
        allCookies().contains {
            let domain = $0.domain.trimmingCharacters(in: CharacterSet(charactersIn: "."))
            let name = $0.name.lowercased()
            return domain == "webvpn.neu.edu.cn" && (name.contains("wengine") || name.contains("vpn_ticket") || name.contains("webvpn"))
        }
    }

    /// 丢弃现有 WebVPN 网关票据（票据可能与浏览器 UA 绑定被拒，重换后再试）。
    func removeWebVPNTickets() {
        locked {
            for (id, entry) in store {
                guard id.contains("webvpn.neu.edu.cn") else { continue }
                let name = entry.cookie.name.lowercased()
                if name.contains("wengine") || name.contains("vpn_ticket") || name.contains("webvpn") {
                    store[id] = nil
                }
            }
        }
    }

    func snapshot() -> [String: [String: String]] {
        var result: [String: [String: String]] = [:]
        for cookie in allCookies() { result[cookie.domain, default: [:]][cookie.name] = cookie.value }
        return result
    }
}

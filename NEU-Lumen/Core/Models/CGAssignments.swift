import Foundation

struct CGProblem: Identifiable, Hashable, Codable {
    enum Status: String { case complete, needsWork, notSubmitted, submitted }
    let id: String
    let title: String
    let url: URL?
    let statusText: String
    // proNum can restart at 1 after the instructor replaces questions.
    var detailID: String? = nil
    private static let scoreRegex = try! NSRegularExpression(pattern: #"得分\s*[:：]\s*([\d.]+)"#)
    private static let submittedAtRegex = try! NSRegularExpression(pattern: #"最后一次提交时间\s*[:：]\s*(\d{4}-\d{2}-\d{2}\s+\d{2}:\d{2}(?::\d{2})?)"#)
    private static let testResultsRegex = try! NSRegularExpression(pattern: #"(?<!共有)测试数据\s*(\d+)[\s\S]*?(?=共有测试数据|测试数据\s*\d+|详细|$)"#)
    private static let testCountRegex = try! NSRegularExpression(pattern: #"共有测试数据\s*[:：]?\s*(\d+)"#)

    var scoreText: String { capture(Self.scoreRegex) }
    var submittedAt: String { capture(Self.submittedAtRegex) }
    var testResults: [String] { tests.map(\.text) }
    private var tests: [(number: String, text: String)] {
        Self.testResultsRegex.matches(in: statusText, range: NSRange(statusText.startIndex..., in: statusText)).compactMap {
            guard let range = Range($0.range, in: statusText), let number = Range($0.range(at: 1), in: statusText) else { return nil }
            let digits = statusText[number].drop(while: { $0 == "0" })
            return (digits.isEmpty ? "0" : String(digits), String(statusText[range]).trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    private func capture(_ regex: NSRegularExpression) -> String {
        guard let match = regex.firstMatch(in: statusText, range: NSRange(statusText.startIndex..., in: statusText)),
              let range = Range(match.range(at: 1), in: statusText) else { return "" }
        return String(statusText[range])
    }

    var status: Status {
        if ["还未提交", "尚未提交", "未提交"].contains(where: statusText.contains) { return .notSubmitted }
        if ["未通过", "错误", "部分正确", "未完全正确", "不完全正确", "超时", "超限", "异常", "失败"].contains(where: statusText.contains) { return .needsWork }
        if ["待公布", "待评判", "评测中", "等待测评"].contains(where: statusText.contains) { return .submitted }
        let results = tests
        let countText = capture(Self.testCountRegex)
        if !countText.isEmpty {
            guard let count = Int(countText) else { return .submitted }
            if count > Set(results.map(\.number)).count { return .submitted }
        }
        if !results.isEmpty {
            return results.allSatisfy { $0.text.contains("完全正确") } ? .complete : .submitted
        }
        if statusText.contains("完全正确") { return .complete }
        return .submitted
    }
    var statusLabel: String {
        switch status {
        case .complete: "已完成"
        case .needsWork: "需完善"
        case .notSubmitted: "未提交"
        case .submitted: "完成情况待确认"
        }
    }
}

struct CGAssignment: Identifiable, Hashable, Codable {
    let id: String
    let title: String
    let url: URL?
    var deadlineText: String
    let late: Bool
    let history: Bool
    var loaded: Bool
    let problems: [CGProblem]
    var expectedProblemCount: Int? = nil
    // Older cache entries have no marker. Only a previously verified detail page can be retained.
    var retained: Bool? = nil
    // A partial read can update a deadline without proving all earlier work was submitted.
    var previouslyPending: Bool? = nil

    var completedCount: Int { problems.filter { $0.status == .complete }.count }
    var problemCount: Int { max(problems.count, expectedProblemCount ?? 0) }
    // Older snapshots can mark a page loaded after finding just its first question.
    var hasAllProblems: Bool {
        guard loaded else { return false }
        let ids = Set(problems.map { $0.id.trimmingCharacters(in: .whitespacesAndNewlines) })
        guard !ids.contains(""), ids.count == problems.count else { return false }
        if let expectedProblemCount { return problems.count == expectedProblemCount }
        return !problems.isEmpty
    }
    var isComplete: Bool {
        retained != true && previouslyPending != true && hasAllProblems && !problems.isEmpty && completedCount == problemCount
    }
    var hasReadEvidence: Bool {
        !problems.isEmpty || hasAllProblems || (expectedProblemCount ?? 0) > 0 || deadline != nil
    }
    var hasPendingEvidence: Bool {
        if previouslyPending == true { return true }
        if retained == true || hasAllProblems { return completedCount < problems.count }
        // A legacy page that claims to be loaded despite mismatched counts isn't reliable.
        return !loaded && problems.contains { [.notSubmitted, .needsWork].contains($0.status) }
    }

    func preservingCoverage(from old: Self) -> Self {
        guard !history, !old.history, old.id == id else { return self }
        // A stale loaded flag cannot verify old answers. Both the reported total and
        // the rows actually seen still constrain a new page with no verified total.
        let verified = old.hasAllProblems || old.retained == true
        if old.loaded && !verified && !hasReadEvidence { return self }
        let priorCount = old.problemCount
        let shortened = expectedProblemCount == nil && problems.count < priorCount
        guard shortened || !hasAllProblems else { return self }
        let deadline = self.deadline == nil && (!old.loaded || verified) ? old.deadlineText : deadlineText
        // Compare the entire question, including the detail ID and the latest answer.
        // A new title or a reopened question must remain visible even on a short page.
        let unchanged = shortened && Set(problems).isSubset(of: Set(old.problems))
        let total = problemCount < priorCount ? priorCount : expectedProblemCount
        if (problems.isEmpty || unchanged), verified, !old.problems.isEmpty {
            return Self(id: id, title: title, url: url, deadlineText: deadline, late: late, history: history,
                        loaded: old.loaded, problems: old.problems,
                        expectedProblemCount: total ?? old.expectedProblemCount, retained: true)
        }
        var partial = self
        partial.loaded = false
        partial.deadlineText = deadline
        partial.expectedProblemCount = total
        if !partial.hasPendingEvidence && old.hasPendingEvidence { partial.previouslyPending = true }
        return partial
    }
    var deadline: Date? {
        guard !deadlineText.isEmpty else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "Asia/Shanghai")
        formatter.dateFormat = deadlineText.filter { $0 == ":" }.count == 1 ? "yyyy-MM-dd HH:mm" : "yyyy-MM-dd HH:mm:ss"
        return formatter.date(from: deadlineText)
    }
}

struct CGAssignmentReport: Codable {
    let assignments: [CGAssignment]
    let warnings: [String]

    static let missingCurrentMessage = "未读取到当前 CG 作业，请在网页核对后重试。"
    var hasCurrentRead: Bool { assignments.contains { !$0.history && $0.hasReadEvidence } }

    static func decode(_ raw: Any) throws -> CGAssignmentReport {
        guard let payload = raw as? [String: Any] else { throw NetworkError(message: "CG 作业返回格式异常") }
        if let error = payload["error"] as? String { throw NetworkError(message: error) }
        guard let rows = payload["assignments"] as? [[String: Any]], !rows.isEmpty else {
            throw NetworkError(message: "未读取到 CG 作业，请打开平台登录后同步")
        }
        let assignments = rows.compactMap { row -> CGAssignment? in
            guard let id = (row["id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty else { return nil }
            let expected = problemCount(row["expectedCount"])
            let entries = row["problems"] as? [[String: Any]] ?? []
            let problems = entries.compactMap { item -> CGProblem? in
                guard let number = (item["id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !number.isEmpty else { return nil }
                return CGProblem(id: id + "." + number, title: item["title"] as? String ?? "第 \(number) 题",
                    url: webURL(item["url"]), statusText: item["statusText"] as? String ?? "",
                    detailID: item["detailID"] as? String)
            }
            return CGAssignment(id: id, title: row["title"] as? String ?? "作业 \(id)",
                url: webURL(row["url"]), deadlineText: row["deadline"] as? String ?? "",
                late: row["late"] as? Bool ?? false, history: row["history"] as? Bool ?? false,
                loaded: row["loaded"] as? Bool == true && entries.count == problems.count &&
                    (row["expectedCount"] == nil || expected == problems.count),
                problems: problems, expectedProblemCount: expected)
        }
        let warnings = payload["warnings"] as? [String] ?? []
        // A detail page may publish a new total or deadline even when all question
        // reads fail. A sidebar with no such evidence cannot replace the saved report.
        guard assignments.contains(where: { $0.hasReadEvidence }) else {
            throw NetworkError(message: warnings.first ?? "未读取到 CG 题目，请打开平台核对后重新同步")
        }
        return CGAssignmentReport(assignments: assignments, warnings: warnings)
    }

    private static func problemCount(_ raw: Any?) -> Int? {
        guard let number = raw as? NSNumber, String(cString: number.objCType) != "c",
              let count = raw as? Int, count >= 0 else { return nil }
        return count
    }

    private static func webURL(_ raw: Any?) -> URL? {
        guard let text = raw as? String, let url = URL(string: text),
              ["http", "https"].contains(url.scheme ?? ""), url.host != nil else { return nil }
        return url
    }

    /// Runs with the CG website's own session, including WebVPN URL prefixes.
    /// Wait briefly for client-rendered controls and click only the visible sign-in action.
    static let campusLoginScript = #"""
    function clickLogin() {
      const nodes = Array.from(document.querySelectorAll('a,button,input[type="button"],input[type="submit"]'));
      const target = nodes.find(node => {
        const text = (node.innerText || node.value || '').replace(/\s+/g, '');
        return text === '校园统一登录' && !node.disabled &&
          node.getAttribute('aria-disabled') !== 'true' && node.getClientRects().length > 0;
      });
      if (!target) return false;
      target.click();
      return true;
    }
    if (clickLogin()) return true;
    return await new Promise(resolve => {
      let timeout;
      const finish = value => {
        observer.disconnect();
        clearTimeout(timeout);
        resolve(value);
      };
      const observer = new MutationObserver(() => { if (clickLogin()) finish(true); });
      observer.observe(document.documentElement, { childList: true, subtree: true, attributes: true });
      timeout = setTimeout(() => finish(false), 5000);
    });
    """#

    static let browserScript = #"""
    const root = new URL(rootURL);
    const original = new URL(originalRootURL);
    const prefix = root.pathname.slice(0, root.pathname.indexOf('/assignment/'));
    const assignments = new Map(), aliases = new Map(), failures = new Map();
    const visited = new Set(), repeated = new Set(), detailLinks = new WeakMap(), warnings = [];
    const clean = value => (value || '').replace(/\s+/g, ' ').trim();
    const field = (url, name) => {
      for (const [key, value] of url.searchParams) {
        if (key.toLowerCase() === name && value.length <= 256 && value.trim()) return value.trim();
      }
      return '';
    };
    const assignmentID = url => field(url, 'assignid');
    function route(raw, pageURL) {
      try {
        if (!raw || /^\s*(?:#|javascript:)/i.test(raw)) return null;
        let url = new URL(raw.replace(/&amp;/gi, '&'), pageURL);
        if (url.username || url.password || !/^https?:$/.test(url.protocol)) return null;
        if (url.host === original.host && url.pathname.startsWith('/assignment/')) {
          url = new URL(prefix + url.pathname + url.search, root.origin);
        } else if (raw.startsWith('/assignment/')) url = new URL(prefix + raw, root.origin);
        if (url.origin !== root.origin || !url.pathname.startsWith(prefix + '/assignment/')) return null;
        url.hash = '';
        return url;
      } catch (_) { return null; }
    }
    function links(el, pageURL) {
      const urls = [];
      for (const name of ['href', 'data-href', 'data-url', 'onclick']) {
        const raw = clean(el.getAttribute(name));
        if (!raw) continue;
        // Read literal URLs only. The site's handlers must never run during sync.
        const args = name === 'onclick' || /^javascript:/i.test(raw)
          ? [...raw.matchAll(/(['"])([^'"]*?\.jsp(?:\?[^'"]*)?)\1/gi)].map(m => m[2]) : [raw];
        for (const value of args) {
          const url = route(value, pageURL);
          if (url) urls.push(url);
        }
      }
      return urls;
    }
    function listPage(url) {
      if (!/^(?:index\.jsp)?$/i.test(url.pathname.slice(root.pathname.length))) return false;
      return [...url.searchParams].every(([key, value]) =>
        /^(assignid|courseid|classid|semesterid|termid|groupid)$/i.test(key)
        || (/^(page|pageno|pagenum|pageindex|currentpage|p|offset|start|pagesize)$/i.test(key) && /^\d{1,5}$/.test(value)));
    }
    const pagerField = /^(page|pageno|pagenum|pageindex|currentpage|p|offset|start)$/i;
    const problemPage = url => /^(?:programList(?:_\w+)?|problemContent(?:_\w+)?)\.jsp$/i.test(url.pathname.split('/').at(-1))
      && ![...url.searchParams.keys()].some(key => /^(?:action|submit|delete|save|method)$/i.test(key));
    function assignment(id, title, url, history = false, late = false) {
      if (!assignments.has(id)) {
        assignments.set(id, {id, title: title || ('作业 ' + id), url, history, late,
          loaded: false, deadline: '', problems: []});
        aliases.set(id, new Map());
      }
      return assignments.get(id);
    }
    const generic = /^(?:第 .* 题|查看|查看详情|题目详情|详情|题目内容)$/;
    function oneProblem(entries, pageID) {
      if (entries.length === 1) return true;
      const names = entries.map(e => e.name).filter(name => name && !generic.test(name));
      const keys = entries.flatMap(e => e.keys);
      return new Set(names).size <= 1 && new Set(entries.map(e => e.position).filter(Boolean)).size <= 1 &&
        new Set(entries.map(e => e.id || pageID)).size === 1 &&
        ['pronum:', 'problemid:'].every(prefix => new Set(keys.filter(k => k.startsWith(prefix))).size <= 1);
    }
    function mergeDetails(problem, name, state) {
      if (name && generic.test(problem.title)) problem.title = name;
      // Keep conflicting evidence for the native status rules, regardless of page order.
      if (!problem.statusText.includes(state)) {
        problem.statusText = state.includes(problem.statusText) ? state : problem.statusText + ' ' + state;
      }
    }
    async function get(url) {
      const controller = new AbortController();
      const timeout = setTimeout(() => controller.abort(), 12000);
      try {
        const response = await fetch(url, {credentials: 'include', signal: controller.signal});
        if (!response.ok) throw new Error('HTTP ' + response.status);
        const bytes = await response.arrayBuffer();
        const header = response.headers.get('content-type') || '';
        const preview = new TextDecoder().decode(bytes);
        const charset = header.match(/charset=([\w-]+)/i)?.[1] || preview.match(/charset=["']?([\w-]+)/i)?.[1] || 'utf-8';
        const html = new TextDecoder(charset).decode(bytes);
        const doc = new DOMParser().parseFromString(html, 'text/html');
        if (!html.trim() || doc.querySelector('input[type="password"]') || !route(response.url, rootURL)) {
          throw new Error('请打开 CG 网页完成登录后同步作业');
        }
        return {doc, url: response.url};
      } finally { clearTimeout(timeout); }
    }
    function parse(doc, pageURL, requestedID) {
      const controls = [...doc.querySelectorAll('span.text-muted, [href], [onclick], [data-href], [data-url]')]
        .map(el => ({el, urls: links(el, pageURL)}));
      const menu = new Map(), pages = new Map(), rows = new Map(), ids = new Set();
      const excluded = new Set(doc.querySelectorAll('script,style,noscript,template,[hidden]'));
      let activeID = '', history = false;
      for (const {el, urls} of controls) {
        if (el.matches('span.text-muted') && /历史|当前/.test(el.textContent)) history = el.textContent.includes('历史');
        for (const url of urls) {
          const id = assignmentID(url);
          if (listPage(url)) {
            // Sidebar assignment links can reset the page number on selection.
            const page = [...url.searchParams].find(([key]) => pagerField.test(key));
            const menuStart = page && Number(page[1]) <= 1 && id && el.closest('.col-2') && !el.closest('.pagination');
            if (page && !menuStart) {
              pages.set(url.href, url);
              continue;
            }
            if (!id) continue;
            excluded.add(el.closest('.col-2,aside,nav,.sidebar,[role="navigation"]') || el);
            if (el.closest('.active,[aria-current="page"]')) activeID = id;
            const copy = el.cloneNode(true);
            copy.querySelectorAll('.badge').forEach(badge => badge.remove());
            if (!menu.has(id)) menu.set(id, [clean(copy.textContent), url.href, history, /补交/.test(el.textContent)]);
          } else if (problemPage(url)) {
            const keys = ['pronum', 'problemid'].flatMap(key => {
              const value = field(url, key);
              return value ? [key + ':' + value] : [];
            });
            if (!keys.length && ![...url.searchParams.keys()].some(key => /^(pronum|problemid)$/i.test(key))) continue;
            if (id) ids.add(id);
            const row = el.closest('tr,.problem-item,.list-group-item') || el;
            excluded.add(row);
            if (!rows.has(row)) rows.set(row, []);
            const caption = clean(el.textContent || el.getAttribute('title'));
            const label = caption.match(/^(\d+)[.、]\s*/);
            rows.get(row).push({el, url, keys, id, cell: el.closest('td'), position: label?.[1],
              name: label ? caption.slice(label[0].length) : caption});
          }
        }
      }
      const onlyID = items => items.size === 1 ? items.keys().next().value : '';
      const pagerID = onlyID(new Set([...pages.values()].map(assignmentID).filter(Boolean)));
      // An unrelated page link must not override the assignment menu or explicit problem IDs.
      const inferred = !ids.size && (!menu.size || menu.has(pagerID)) ? pagerID : '';
      const pageID = assignmentID(new URL(pageURL)) || requestedID || activeID || onlyID(ids) || inferred || onlyID(menu);
      if (requestedID && (pageID !== requestedID || (activeID && activeID !== requestedID) ||
          (ids.size && !ids.has(requestedID)))) throw new Error('返回了其他作业页面');
      for (const [id, details] of menu) assignment(id, ...details);
      const title = clean(doc.querySelector('h4,h3')?.textContent);
      if (pageID) {
        // Ignore sidebar badges, archived deadlines and question titles without
        // mutating the parsed DOM used below for grading and detail links.
        const walker = doc.createTreeWalker(doc.body, NodeFilter.SHOW_ELEMENT | NodeFilter.SHOW_TEXT, {
          acceptNode(node) {
            if (excluded.has(node)) return NodeFilter.FILTER_REJECT;
            return node.nodeType === Node.TEXT_NODE ? NodeFilter.FILTER_ACCEPT : NodeFilter.FILTER_SKIP;
          }
        });
        const parts = [];
        for (let node; (node = walker.nextNode());) parts.push(node.nodeValue);
        const text = clean(parts.join(' '));
        const time = text.match(/(?:作业时间\s*[:：]?\s*[\d-]+\s+[\d:]+\s*(?:至|到|~|—)|截止时间\s*[:：]?)\s*(\d{4}-\d{1,2}-\d{1,2}\s+\d{1,2}:\d{2}(?::\d{2})?)/);
        const count = text.match(/共\s*(\d+)\s*(?:道|个)?\s*题/);
        const item = assignment(pageID, title, pageURL);
        if (time) item.deadline = time[1];
        if (count) {
          const total = Number(count[1]);
          if (Number.isSafeInteger(total)) item.expectedCount = Math.max(item.expectedCount || 0, total);
          else failures.set(pageID, '题目总数无效');
        }
      }
      let found = false, added = false;
      for (const [row, rowLinks] of rows) {
        const local = rowLinks.filter(e => !pageID || !e.id || e.id === pageID);
        const entries = local.filter(e => e.keys.length);
        if (!entries.length) {
          if (local.length && pageID) failures.set(pageID, '题目链接缺少编号');
          continue;
        }
        const cells = [...row.children].filter(el => el.tagName === 'TD');
        const statuses = new Map(), rowControls = new Set(rowLinks.map(e => e.el));
        // Titles can themselves contain “未提交” or “完全正确”. Collect every
        // result without including a problem control or counting nested spans twice.
        const stateText = element => {
          const walker = doc.createTreeWalker(element, NodeFilter.SHOW_TEXT);
          const parts = [];
          for (let node; (node = walker.nextNode());) {
            let parent = node.parentElement;
            while (parent && parent !== row && !rowControls.has(parent)) parent = parent.parentElement;
            if (!rowControls.has(parent)) parts.push(node.nodeValue);
          }
          return clean(parts.join(' '));
        };
        for (const cell of cells) {
          const text = stateText(cell);
          if (/提交|得分|正确|错误|失败|通过|测试数据|超时|超限|异常|待公布|待评判|评测中|等待测评/.test(text)) statuses.set(cell, text);
        }
        // One row can have both the older proNum link and an opaque AI-panel
        // problemID. Group aliases only when the row identifies one problem.
        const gradedCells = new Set(entries.map(e => e.cell).filter(cell => statuses.has(cell)));
        const single = gradedCells.size <= 1 && oneProblem(entries, pageID);
        const status = [...statuses.values()].join(' ') || [...row.querySelectorAll('.status,.result')]
          .filter(el => !row.contains(el.parentElement.closest('.status,.result')))
          .map(stateText).filter(Boolean).join(' ');
        for (const entry of entries) {
          const id = entry.id || pageID;
          if (!id) continue;
          found = true;
          const item = assignment(id, title, pageURL), index = aliases.get(id);
          const group = single ? entries : entries.filter(e => e.cell === entry.cell);
          const paired = single || (entry.cell && oneProblem(group, pageID));
          let keys = paired ? group.flatMap(e => e.keys) : entry.keys;
          const ordinal = keys.find(k => k.startsWith('pronum:'));
          const detail = keys.find(k => k.startsWith('problemid:'));
          // Some pages restart numbering. Once two detail IDs claim an ordinal,
          // it can no longer be used alone to join or open either question.
          const prior = index.get(ordinal), link = detailLinks.get(prior);
          if (detail && link && link.key !== detail) {
            prior.url = link.url;
            index.set(ordinal, null);
          }
          if (!detail && prior && entry.name && !generic.test(entry.name) && !generic.test(prior.title) && prior.title !== entry.name) {
            failures.set(id, '同一编号对应不同题目');
            continue;
          }
          if (ordinal && index.get(ordinal) === null) {
            if (!detail) { failures.set(id, '题目编号重复'); continue; }
            keys = [detail];
          }
          const primary = keys.includes(ordinal) ? ordinal : keys[0];
          const number = primary.slice(primary.indexOf(':') + 1);
          const name = entry.name;
          const state = single ? status : paired ? statuses.get(entry.cell) || '' : '';
          const matches = new Set(keys.map(key => index.get(key)).filter(Boolean));
          let problem = matches.values().next().value;
          if (!problem) {
            const collision = item.problems.some(p => p.id === number);
            const source = entry.keys.includes(primary) ? entry : group.find(e => e.keys.includes(primary));
            problem = {id: collision ? primary : number, title: name || ('第 ' + number + ' 题'),
              url: source.url.href, statusText: state};
            item.problems.push(problem);
            added = true;
          } else {
            // A later page may be the first to tie two previously separate keys together.
            if (matches.size > 1) {
              problem = item.problems.find(p => matches.has(p));
              for (const p of matches) mergeDetails(problem, p.title, p.statusText);
              for (const [key, p] of index) if (matches.has(p)) index.set(key, problem);
              item.problems = item.problems.filter(p => p === problem || !matches.has(p));
            }
            mergeDetails(problem, name, state);
          }
          if (detail && entry.keys.includes(detail)) {
            problem.detailID = detail.slice('problemid:'.length);
            if (!assignmentID(new URL(problem.url))) problem.url = entry.url.href;
            detailLinks.set(problem, {key: detail, url: entry.url.href});
          }
          keys.forEach(key => index.set(key, problem));
        }
      }
      const next = [...pages.values()].filter(url => pageID && (!assignmentID(url) || assignmentID(url) === pageID));
      return {id: pageID, next, found, added};
    }
    let remaining = 100;
    const key = (url, id) => {
      const normalized = new URL(url);
      normalized.searchParams.sort();
      return id + '|' + normalized.href;
    };
    async function readPages(first) {
      const queue = [...first.next], id = first.id;
      while (queue.length) {
        const url = queue.shift(), token = key(url, id);
        if (visited.has(token)) continue;
        if (!remaining) { failures.set(id, '达到本次读取上限'); break; }
        visited.add(token);
        remaining--;
        try {
          const page = await get(url.href);
          const parsed = parse(page.doc, page.url, id);
          if (!parsed.found) failures.set(id, '分页未读取到题目');
          else if (!parsed.added && [...url.searchParams].some(([name, value]) => pagerField.test(name) && Number(value) > 1)) {
            repeated.add(id);
          }
          queue.push(...parsed.next);
        } catch (error) { failures.set(id, error.message); }
      }
    }
    try {
      const first = await get(rootURL);
      const current = parse(first.doc, first.url, '');
      visited.add(key(first.url, current.id));
      await readPages(current);
      // The JSP platform keeps the selected assignment in the session. Finish
      // pagination before switching assignments and retry an incomplete landing page.
      for (const item of assignments.values()) {
        if (!remaining) break;
        if (item.problems.length && item.problems.length >= (item.expectedCount || 0)) continue;
        if (!item.problems.length && item.expectedCount === 0) continue;
        const token = key(item.url, item.id);
        if (visited.has(token)) continue;
        visited.add(token);
        remaining--;
        try {
          const page = await get(item.url);
          await readPages(parse(page.doc, page.url, item.id));
        } catch (error) { failures.set(item.id, error.message); }
      }
      if (!assignments.size) return {error: '未读取到 CG 作业，请打开平台登录后同步'};
      for (const item of assignments.values()) {
        const count = item.problems.length, expected = item.expectedCount;
        if (expected === undefined && repeated.has(item.id)) failures.set(item.id, '分页重复，无法确认题目总数');
        if (count > expected) failures.set(item.id, '读取题数与公布数量不符');
        item.loaded = !failures.has(item.id) && (expected === undefined ? count > 0 : count === expected);
        if (!item.loaded) {
          const message = failures.get(item.id) || (expected ? '已读取 ' + count + ' / ' + expected + ' 题' :
            remaining ? '未读取到题目' : '达到本次读取上限');
          warnings.push(item.title + '：' + message + '，请在网页核对');
        }
      }
      return {assignments: [...assignments.values()], warnings};
    } catch (error) { return {error: 'CG 作业同步失败：' + error.message}; }
    """#
}

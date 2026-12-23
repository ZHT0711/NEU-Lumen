import SwiftUI
import WebKit

struct NativeServiceDocumentView: View {
    let browser: PortalBrowser
    let service: NativeCampusService
    var active = true
    let showWebsite: () -> Void
    @Environment(AppEnvironment.self) private var environment
    @State private var document: NativeServiceDocument?
    @State private var values: [String: String] = [:]
    @State private var error: String?
    @State private var busy = false
    @State private var pendingAction: NativeServiceDocument.Action?
    @State private var confirmedAction: NativeServiceDocument.Action?
    @State private var request = UUID()
    @State private var fieldRevisions: [String: UUID] = [:]
    @State private var choiceQueries: [String: String] = [:]
    @State private var tableQueries: [String: String] = [:]
    @State private var pagingTask: Task<Void, Never>?
    @State private var pageNotice: String?
    private static let world = WKContentWorld.world(name: "NEULumen.ServiceDocument")

    private var fieldsHeading: String {
        switch service {
        case .telephone: "查询条件"
        case .affairs: "申请表单"
        case .payment: "查询与缴费信息"
        default: "查询条件与业务表单"
        }
    }

    var body: some View {
        List {
            if browser.isLoading || (busy && document == nil) {
                ProgressView(service == .telephone ? "正在加载电话簿…" : "读取学校页面…")
            }
            if let error {
                Section {
                    Text(error).foregroundStyle(.secondary)
                    Button("重新读取") { Task { await read() } }
                    Button("打开学校页面") { Task { await openWebsite() } }
                }
            }
            if let pageNotice {
                Section {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text(pageNotice).font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
            if let document {
                ForEach(Array(document.notices.enumerated()), id: \.offset) { _, notice in
                    Text(notice).foregroundStyle(.orange).textSelection(.enabled)
                }
                if !document.fields.isEmpty {
                    Section(fieldsHeading) {
                        ForEach(document.fields) { field in fieldEditor(field) }
                    }
                }
                ForEach(document.tables) { table in
                    tableSection(table)
                }
                let pages = document.actions.filter(\.isPaging)
                if !pages.isEmpty {
                    Section("翻页") {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack {
                                ForEach(pages) { action in
                                    Button(action.title) { startPaging(action) }
                                        .frame(minWidth: 44, minHeight: 44).buttonStyle(.bordered)
                                }
                            }
                        }
                    }
                }
                if document.actions.contains(where: { !$0.isPaging }) {
                    Section("学校页面操作") {
                        ForEach(document.actions.filter { !$0.isPaging }) { action in
                            Button {
                                if action.query == true { Task { await activate(action) } }
                                else { pendingAction = action }
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(action.title)
                                    if !action.context.isEmpty && action.query != true { Text(action.context).font(.caption).foregroundStyle(.secondary) }
                                }
                            }
                        }
                    }
                }
                if document.needsWeb || (document.fields.isEmpty && document.tables.isEmpty) {
                    Section {
                        Text("当前页面含学校自定义控件、附件或认证流程时，可在学校页面继续办理。").font(.footnote).foregroundStyle(.secondary)
                    }
                }
                Section {
                    Button(service == .telephone ? "打开学校电话簿" : "在学校页面继续", systemImage: "arrow.up.right.square") {
                        Task { await openWebsite() }
                    }
                }
            }
        }
        .disabled(busy)
        .scrollDismissesKeyboard(.interactively)
        .privacySensitive()
        .task(id: String(active) + String(browser.isLoading) + (browser.currentURL?.absoluteString ?? "") + environment.session.requestEpoch.uuidString) {
            pagingTask?.cancel()
            pagingTask = nil
            pageNotice = nil
            guard active else { return }
            if service == .telephone, !browser.isLoading, let cached = browser.telephoneDirectory,
               cached.epoch == environment.session.requestEpoch, cached.revision == browser.documentRevision {
                if document?.token != cached.document.token {
                    document = cached.document
                    let drafts = browser.takeNativeFormDraft(for: cached.document)
                    values = Dictionary(uniqueKeysWithValues: cached.document.fields.map { ($0.id, drafts[$0.id] ?? $0.value) })
                    error = nil
                }
                return
            }
            document = nil; values = [:]; pendingAction = nil; confirmedAction = nil; fieldRevisions = [:]; choiceQueries = [:]; tableQueries = [:]
            if !browser.isLoading { await read() }
        }
        .refreshable { await read(preservingEdits: true) }
        .onDisappear {
            pagingTask?.cancel()
            pagingTask = nil
            pageNotice = nil
            browser.saveNativeFormDraft(document: document, values: values)
            fieldRevisions = [:]
        }
        .task(id: active) {
            guard active else { return }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                guard !busy, !browser.isLoading, pendingAction == nil, confirmedAction == nil else { continue }
                let status = try? await execute(command: "watch")
                guard status?["changed"] as? Bool == true, !busy, pendingAction == nil, confirmedAction == nil else { continue }
                await read(preservingEdits: true)
            }
        }
        .sheet(item: $pendingAction, onDismiss: {
            guard let action = confirmedAction else { return }
            confirmedAction = nil
            Task { await activate(action) }
        }) { action in
            NavigationStack {
                List {
                    Section("学校操作") {
                        Text(action.title).font(.headline)
                        if !action.context.isEmpty { Text(action.context).textSelection(.enabled) }
                    }
                    if let document {
                        Section("当前表单内容") {
                            ForEach(document.fields) { field in LabeledContent(field.label, value: displayValue(field)) }
                        }
                    }
                    Section {
                        Text("继续后执行学校页面的对应操作，并展示学校返回的页面以核对办理或订单结果。").font(.footnote)
                        Button("继续「\(action.title)」") {
                            confirmedAction = action
                            pendingAction = nil
                        }.disabled(busy)
                    }
                }
                .navigationTitle("核对操作").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { pendingAction = nil } } }
            }
        }
    }

    @ViewBuilder private func tableSection(_ table: NativeServiceDocument.Table) -> some View {
        let canFilter = service != .telephone && table.supportsRoomFilter
        let query = canFilter ? (tableQueries[table.id] ?? "") : ""
        let hasQuery = !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let rows = table.filteredRows(matching: query)
        Section(service == .telephone ? "办公联系方式" : table.title) {
            switch table.state {
            case .loading:
                ProgressView("正在读取学校当前页…")
            case .unqueried:
                Text("尚未加载查询结果，请先选择条件并查询。")
                    .font(.subheadline).foregroundStyle(.secondary)
            case .placeholder:
                Text("当前页只有占位内容，无法确认教室或空闲时间；未作为查询结果，请以学校原页为准。")
                    .font(.subheadline).foregroundStyle(.secondary)
            case .empty(let message):
                Text(message.map { "学校当前页未返回结果（\($0)）。" } ?? "学校当前页未返回结果行。")
                    .font(.subheadline).foregroundStyle(.secondary)
            case .results:
                if canFilter {
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                        TextField("筛选当前页的楼栋或教室号", text: Binding(
                            get: { tableQueries[table.id] ?? "" },
                            set: { tableQueries[table.id] = $0 }
                        ))
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        if hasQuery {
                            Button("清空筛选", systemImage: "xmark.circle.fill") {
                                tableQueries[table.id] = ""
                            }
                            .labelStyle(.iconOnly).foregroundStyle(.secondary)
                            .frame(minWidth: 44, minHeight: 44)
                        }
                    }
                }
                if rows.isEmpty {
                    Text(hasQuery
                         ? "当前页已读取的 \(table.dataRows.count) 条结果中没有匹配行。筛选只作用于当前页。"
                         : "当前页已读取的 \(table.dataRows.count) 条结果中没有可显示的行。")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                        tableRow(table, row: row)
                    }
                }
                if canFilter, !(hasQuery && rows.isEmpty) {
                    Text(hasQuery
                         ? "学校当前页读取到 \(table.dataRows.count) 条结果，当前筛选显示 \(rows.count) 条。筛选仅作用于当前页。"
                         : "学校当前页读取到 \(table.dataRows.count) 条结果。")
                        .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                }
            }
            if table.truncated {
                Text("当前页仅读取前 200 条，未读取的行不作推断。").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private func tableRow(_ table: NativeServiceDocument.Table, row: [String]) -> some View {
        if service == .telephone, let entry = CampusPhoneEntry(cells: row) {
            CampusPhoneRow(entry: entry)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(row.enumerated()), id: \.offset) { index, value in
                    if index < table.headers.count && !table.headers[index].isEmpty {
                        LabeledContent(table.headers[index], value: value.isEmpty ? "未提供" : value)
                    } else if !value.isEmpty {
                        Text(value)
                    }
                }
            }.font(.subheadline).textSelection(.enabled).padding(.vertical, 4)
        }
    }

    @ViewBuilder private func fieldEditor(_ field: NativeServiceDocument.Field) -> some View {
        let binding = Binding(get: { values[field.id] ?? field.value }, set: { value in
            values[field.id] = value
            if ["select", "radio", "checkbox", "toggle", "choice", "multiselect", "date", "time", "datetime-local"].contains(field.kind) {
                queueUpdate(field, value: value)
            }
        })
        let label = service == .telephone && field.commit == "live" ? "搜索部门、办公室或地址" : field.label
        let title = label + (field.required ? " *" : "")
        if field.readOnly {
            VStack(alignment: .leading, spacing: 4) {
                LabeledContent(title, value: displayValue(field)).textSelection(.enabled)
                if let hint = field.hint { Text(hint).font(.caption).foregroundStyle(.secondary) }
            }
        } else if ["checkbox", "toggle"].contains(field.kind) {
            Toggle(title, isOn: Binding(get: { binding.wrappedValue == "true" }, set: { binding.wrappedValue = String($0) }))
        } else if field.kind == "choice" {
            VStack(alignment: .leading, spacing: 6) {
                LabeledContent(title, value: field.value.isEmpty ? "请选择" : field.value)
                if field.expanded != true {
                    Button("选择\(field.label)", systemImage: "chevron.down") { Task { await open(field) } }
                } else {
                    if field.search != nil {
                        let key = field.key ?? field.id
                        let query = Binding(get: { choiceQueries[key] ?? field.search ?? "" }, set: { choiceQueries[key] = $0 })
                        HStack {
                            TextField("查找\(field.label)", text: query)
                                .submitLabel(.search).autocorrectionDisabled()
                                .onSubmit { Task { await control(field, command: "filter", value: query.wrappedValue) } }
                            Button("查找") { Task { await control(field, command: "filter", value: query.wrappedValue) } }
                        }
                    }
                    if field.options.isEmpty {
                        Text("学校暂未提供匹配选项").font(.caption).foregroundStyle(.secondary)
                    }
                    ForEach(Array(field.options.enumerated()), id: \.offset) { _, option in
                        Button { queueUpdate(field, value: option.value) } label: {
                            HStack {
                                Text(option.title)
                                Spacer()
                                if option.selected == true { Image(systemName: "checkmark") }
                            }
                        }
                        .accessibilityValue(option.selected == true ? "已选" : "未选")
                    }
                    Button("完成选择", systemImage: "checkmark.circle") { Task { await control(field, command: "close") } }
                    if field.multiple == true {
                        Text("可选择多项，完成后更新关联条件。").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        } else if field.kind == "multiselect" {
            VStack(alignment: .leading) {
                Text(title).font(.subheadline)
                ForEach(Array(field.options.enumerated()), id: \.offset) { _, option in
                    Toggle(option.title, isOn: Binding(get: { selectedValues(binding.wrappedValue).contains(option.value) }, set: { selected in
                        var choices = selectedValues(binding.wrappedValue)
                        if selected { choices.insert(option.value) } else { choices.remove(option.value) }
                        let ordered = field.options.filter { choices.contains($0.value) }.map(\.value)
                        if let data = try? JSONEncoder().encode(ordered), let value = String(data: data, encoding: .utf8) { binding.wrappedValue = value }
                    }))
                }
            }
        } else if ["date", "time", "datetime-local"].contains(field.kind) {
            VStack(alignment: .leading) {
                if dateValue(field.value, kind: field.kind) == nil {
                    Text("\(title)：\(field.value.isEmpty ? "请选择" : field.value)").font(.subheadline)
                }
                if binding.wrappedValue.isEmpty {
                    Button(field.kind == "date" ? "设为今天" : "使用当前时间") { binding.wrappedValue = dateText(Date(), kind: field.kind) }
                }
                DatePicker(title, selection: Binding(get: { dateValue(binding.wrappedValue, kind: field.kind) ?? Date() }, set: {
                    binding.wrappedValue = dateText($0, kind: field.kind)
                }), displayedComponents: field.kind == "time" ? [.hourAndMinute] : field.kind == "date" ? [.date] : [.date, .hourAndMinute])
                    .environment(\.timeZone, TimeZone(identifier: "Asia/Shanghai")!)
            }
        } else if field.kind == "select" || field.kind == "radio" {
            Picker(title, selection: binding) {
                if !field.options.contains(where: { $0.value == binding.wrappedValue }) { Text("请选择").tag(binding.wrappedValue) }
                ForEach(Array(field.options.enumerated()), id: \.offset) { _, option in Text(option.title).tag(option.value) }
            }
        } else if field.kind == "textarea" {
            VStack(alignment: .leading) {
                Text(title).font(.subheadline)
                TextEditor(text: binding).frame(minHeight: 100)
            }
        } else if field.commit == "live" {
            HStack {
                if service == .telephone {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                }
                TextField(title, text: binding).submitLabel(.search).autocorrectionDisabled()
                    .onSubmit { queueUpdate(field, value: binding.wrappedValue) }
                if service == .telephone, !binding.wrappedValue.isEmpty {
                    Button("清空搜索", systemImage: "xmark.circle.fill") {
                        binding.wrappedValue = ""
                        queueUpdate(field, value: "")
                    }
                    .labelStyle(.iconOnly).foregroundStyle(.secondary)
                    .frame(minWidth: 44, minHeight: 44)
                }
                Button("搜索") { queueUpdate(field, value: binding.wrappedValue) }
            }
            .buttonStyle(.borderless)
        } else if field.commit == "page" {
            HStack {
                TextField(title, text: binding).keyboardType(.asciiCapableNumberPad)
                Button("跳转") { queueUpdate(field, value: binding.wrappedValue) }
            }
        } else {
            TextField(title, text: binding, prompt: Text(field.kind == "date" ? "YYYY-MM-DD" : title))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(keyboard(for: field))
        }
    }

    private func execute(command: String, actionID: String = "", fieldValues: [String: String]? = nil) async throws -> [String: Any] {
        let session = environment.session
        let epoch = session.requestEpoch
        guard session.phase == .loggedIn, let url = browser.webView.url else { throw CancellationError() }
        let original = WebVPN.unwrap(url) ?? url
        guard service.allowsNativeDocument(original), let host = original.host?.lowercased(), service.owns(host: host) else {
            throw NetworkError(message: "请先在学校页面完成认证并进入\(service.title)，再切换原生视图")
        }
        let raw = try await browser.webView.callAsyncJavaScript(NativeServiceDocument.bridge, arguments: [
            "command": command, "token": document?.token ?? "", "actionID": actionID, "values": fieldValues ?? values,
        ], in: nil, contentWorld: Self.world)
        guard session.phase == .loggedIn, session.requestEpoch == epoch, !Task.isCancelled else { throw CancellationError() }
        guard command == "act" || browser.webView.url == url else { throw CancellationError() }
        guard let result = raw as? [String: Any] else { throw NetworkError(message: "学校页面暂未提供可读取内容") }
        if let code = result["error"] as? String {
            if code == "validation" { throw NetworkError(message: (result["message"] as? String) ?? "请在学校页面检查必填字段") }
            throw NetworkError(message: "学校页面内容已变化，请重新读取并核对后继续")
        }
        return result
    }

    private func read(preservingEdits: Bool = false, changedKey: String? = nil) async {
        pagingTask?.cancel()
        pagingTask = nil
        pageNotice = nil
        let drafts: [String: String] = preservingEdits ? Dictionary((document?.fields ?? []).compactMap { field in
            guard let key = field.key, key != changedKey, let value = values[field.id], value != field.value else { return nil }
            return (key, value)
        }, uniquingKeysWith: { first, _ in first }) : [:]
        let token = UUID(); request = token
        busy = true
        defer { if request == token { busy = false } }
        do {
            if service == .payment { await browser.prefillElectricityRoom(environment.repository.electricRoomCode) }
            let raw = try await execute(command: "read")
            let result = try JSONDecoder().decode(NativeServiceDocument.self, from: JSONSerialization.data(withJSONObject: raw))
            guard request == token else { return }
            let cachedDrafts = browser.takeNativeFormDraft(for: result)
            let sameFormIdentity = document.map { NativeFormDraftCache().matchesContext($0, result) } ?? false
            adoptRead(result, previous: document, drafts: drafts, cachedDrafts: cachedDrafts,
                      sameFormIdentity: sameFormIdentity)
            if result.requiresWebsite == true { showWebsite() }
        } catch {
            guard request == token, !NetworkError.isCancellation(error) else { return }
            document = nil; values = [:]; tableQueries = [:]; self.error = NetworkError.from(error).message
        }
    }

    private func adoptRead(_ result: NativeServiceDocument, previous: NativeServiceDocument?,
                           drafts: [String: String], cachedDrafts: [String: String], sameFormIdentity: Bool) {
        let previousTables = Dictionary(uniqueKeysWithValues: (previous?.tables ?? []).map { ($0.id, $0) })
        document = result
        let tableIDs = Set(result.tables.map(\.id))
        tableQueries = tableQueries.filter { tableIDs.contains($0.key) }
        for table in result.tables {
            guard let old = previousTables[table.id] else { continue }
            if old.title != table.title || old.headers != table.headers || old.rows != table.rows ||
                old.loading != table.loading || old.emptyMessage != table.emptyMessage {
                tableQueries[table.id] = nil
            }
        }
        if service == .telephone {
            browser.telephoneDirectory = (result, browser.documentRevision, environment.session.requestEpoch)
        }
        values = Dictionary(uniqueKeysWithValues: result.fields.map { field in
            let canKeepQuery = service == .academic && field.queryField == true
            let localDraft = (sameFormIdentity || canKeepQuery) ? field.key.flatMap { drafts[$0] } : nil
            let draft = localDraft ?? cachedDrafts[field.id]
            let valid = draft.map { value in
                !field.readOnly && (!["select", "radio", "choice"].contains(field.kind) || field.options.contains { $0.value == value })
            } ?? false
            return (field.id, valid ? draft! : field.value)
        })
        error = nil
    }

    private func keyboard(for field: NativeServiceDocument.Field) -> UIKeyboardType {
        if field.kind == "email" { return .emailAddress }
        if field.kind == "tel" { return .phonePad }
        if field.kind == "url" { return .URL }
        let name = field.label + " " + (field.key ?? "")
        if field.kind == "number" || name.range(of: "金额|费额|充值金额|amount|money|price", options: [.regularExpression, .caseInsensitive]) != nil { return .decimalPad }
        if name.range(of: "房间码|房间号|寝室号|学号|工号|roomCode|roomNo|studentNo", options: [.regularExpression, .caseInsensitive]) != nil { return .asciiCapableNumberPad }
        return .default
    }

    private func selectedValues(_ text: String) -> Set<String> {
        guard let data = text.data(using: .utf8), let values = try? JSONDecoder().decode([String].self, from: data) else { return [] }
        return Set(values)
    }

    private func displayValue(_ field: NativeServiceDocument.Field) -> String {
        let value = values[field.id] ?? field.value
        if ["checkbox", "toggle"].contains(field.kind) { return value == "true" ? "已选" : "未选" }
        if field.kind == "multiselect" { return field.options.filter { selectedValues(value).contains($0.value) }.map(\.title).joined(separator: "、") }
        return field.options.first { $0.value == value }?.title ?? value
    }

    private func dateFormatter(kind: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "Asia/Shanghai")
        formatter.dateFormat = kind == "time" ? "HH:mm" : kind == "datetime-local" ? "yyyy-MM-dd'T'HH:mm" : "yyyy-MM-dd"
        formatter.isLenient = false
        return formatter
    }

    private func dateValue(_ text: String, kind: String) -> Date? { dateFormatter(kind: kind).date(from: text) }
    private func dateText(_ date: Date, kind: String) -> String { dateFormatter(kind: kind).string(from: date) }

    private func open(_ field: NativeServiceDocument.Field) async { await control(field, command: "open") }

    private func control(_ field: NativeServiceDocument.Field, command: String, value: String? = nil) async {
        guard !busy else { return }
        busy = true
        do {
            _ = try await execute(command: command, actionID: field.id, fieldValues: value.map { [field.id: $0] } ?? [:])
            try await Task.sleep(for: .milliseconds(150))
            await read(preservingEdits: true)
        } catch {
            if !NetworkError.isCancellation(error) { self.error = NetworkError.from(error).message }
        }
        busy = false
    }

    private func queueUpdate(_ field: NativeServiceDocument.Field, value: String) {
        let key = field.key ?? field.id
        let revision = UUID()
        fieldRevisions[key] = revision
        Task { await update(field, value: value, revision: revision) }
    }

    private func update(_ field: NativeServiceDocument.Field, value: String, revision: UUID) async {
        let key = field.key ?? field.id
        while busy {
            guard fieldRevisions[key] == revision, !Task.isCancelled else { return }
            do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
        }
        guard fieldRevisions[key] == revision, !Task.isCancelled,
              let current = document?.fields.first(where: { ($0.key ?? $0.id) == key }) else { return }
        busy = true
        do {
            _ = try await execute(command: "change", actionID: current.id, fieldValues: [current.id: value])
            try await Task.sleep(for: .milliseconds(200))
            await read(preservingEdits: true, changedKey: fieldRevisions[key] == revision ? current.key : nil)
        } catch {
            if !NetworkError.isCancellation(error) { self.error = NetworkError.from(error).message }
        }
        busy = false
    }

    private func startPaging(_ action: NativeServiceDocument.Action) {
        guard !busy else { return }
        pagingTask?.cancel()
        pageNotice = nil
        pagingTask = Task { @MainActor in await activate(action) }
    }

    private func activate(_ action: NativeServiceDocument.Action) async {
        guard !busy, let original = document else { return }
        if action.isPaging, service == .academic, original.tables.contains(where: \.supportsRoomFilter) {
            await activatePaging(action, original: original)
            return
        }
        busy = true
        defer { busy = false }
        do {
            let result = try await execute(command: "act", actionID: action.id)
            guard result["activated"] as? Bool == true else { return }
            document = nil; values = [:]; tableQueries = [:]
            if service == .academic || action.query == true {
                try await Task.sleep(for: .milliseconds(250))
                await read()
            } else { showWebsite() }
        } catch {
            if !NetworkError.isCancellation(error) { self.error = NetworkError.from(error).message }
            document = nil
        }
    }

    private func activatePaging(_ action: NativeServiceDocument.Action, original: NativeServiceDocument) async {
        let epoch = environment.session.requestEpoch
        let token = UUID()
        request = token
        busy = true
        pageNotice = "正在等待学校返回新页，当前仍显示上一页…"
        defer {
            if request == token {
                pageNotice = nil
                busy = false
            }
        }
        do {
            // 一次点击只执行一次；后续只读回核对，超时也不会重放。
            let result = try await execute(command: "act", actionID: action.id)
            guard result["activated"] as? Bool == true, request == token, !Task.isCancelled,
                  environment.session.requestEpoch == epoch, document?.token == original.token else { return }
            var gate = NativeServicePagingGate(baseline: original)
            while !Task.isCancelled, gate.reads < NativeServicePagingGate.maximumReads {
                try await Task.sleep(for: .milliseconds(NativeServicePagingGate.pollIntervalMilliseconds))
                guard request == token, !Task.isCancelled, environment.session.requestEpoch == epoch,
                      document?.token == original.token else { return }
                let raw = try await execute(command: "read")
                let candidate = try JSONDecoder().decode(NativeServiceDocument.self,
                                                          from: JSONSerialization.data(withJSONObject: raw))
                guard request == token, !Task.isCancelled, environment.session.requestEpoch == epoch,
                      document?.token == original.token else { return }
                switch gate.evaluate(candidate) {
                case .waiting:
                    continue
                case .confirmed:
                    let drafts = browser.takeNativeFormDraft(for: candidate)
                    adoptRead(candidate, previous: original, drafts: [:], cachedDrafts: drafts,
                              sameFormIdentity: false)
                    if candidate.requiresWebsite == true { showWebsite() }
                    return
                case .timedOut:
                    self.error = "尚未确认学校已返回新页，仍显示上一页。可稍后重新读取或打开学校原页；不会重复点击翻页。"
                    return
                }
            }
        } catch {
            guard request == token, !Task.isCancelled, environment.session.requestEpoch == epoch else { return }
            if !NetworkError.isCancellation(error) {
                self.error = "尚未确认学校已返回新页，仍显示上一页。" + NetworkError.from(error).message
            }
        }
    }

    private func openWebsite() async {
        guard document != nil else { showWebsite(); return }
        busy = true
        defer { busy = false }
        do {
            _ = try await execute(command: "fill")
            showWebsite()
        } catch {
            if !NetworkError.isCancellation(error) { self.error = NetworkError.from(error).message }
            document = nil
        }
    }
}

import Observation
import UIKit

final class WebDAVBackupController: UIViewController, UITextFieldDelegate {
    private let environment: AppEnvironment
    private let addressField = UITextField()
    private let usernameField = UITextField()
    private let passwordField = UITextField()
    private let information = UILabel()
    private let failure = UILabel()
    private let progress = UIActivityIndicatorView(style: .medium)
    private let progressRow = UIStackView()
    private var loadTask: Task<Void, Never>?
    private var observedScope: AccountScope?
    private var configuration: WebDAVConfiguration?
    private var owner: AccountScope?
    private var operation: Task<Void, Never>?
    private var message: String?
    private var errorMessage: String?
    private var pending: Confirmation?
    private weak var confirmation: UIAlertController?
    private var address: String {
        get { addressField.text ?? "" }
        set { addressField.text = newValue }
    }
    private var username: String {
        get { usernameField.text ?? "" }
        set { usernameField.text = newValue }
    }
    private var password: String {
        get { passwordField.text ?? "" }
        set { passwordField.text = newValue }
    }
    private var quickServiceCount: Int {
        get { UserDefaults.standard.object(forKey: "lumen.home.quickServiceCount") as? Int ?? 4 }
        set { UserDefaults.standard.set(newValue, forKey: "lumen.home.quickServiceCount") }
    }

    private lazy var save = button("保存连接") { [weak self] in self?.saveConnection() }
    private lazy var upload = button("备份到 WebDAV", icon: "arrow.up.circle") { [weak self] in self?.prepareUpload() }
    private lazy var restoreButton = button("从 WebDAV 恢复", icon: "arrow.down.circle") { [weak self] in self?.prepareRestore() }
    private lazy var remove = button("移除此设备的 WebDAV 连接", icon: "trash", tint: .systemRed) { [weak self] in self?.clearConnection() }

    private struct AccountScope: Equatable {
        let account: String
        let epoch: UUID
    }

    private struct Confirmation {
        enum Action {
            case upload(WebDAVConfiguration, Data, WebDAVBackupClient.UploadCondition)
            case restore(PersonalBackup)
        }

        let scope: AccountScope
        let action: Action

        var title: String {
            switch action {
            case .upload: "覆盖远端备份？"
            case .restore: "恢复个人设置与收藏？"
            }
        }

        var detail: String {
            switch action {
            case .upload: return "会用当前设备的数据替换服务器上的 NEU-Lumen 备份。"
            case .restore(let backup):
                let semesters = backup.settings.personalSemesters
                let semesterNotice = semesters.isEmpty
                    ? "备份中未包含个人学期校准，恢复后将清空本机的个人学期校准。"
                    : "本机现有的个人学期校准将被备份中的 \(semesters.count) 个学期替换。"
                return "备份时间：\(backup.savedAt.formatted(date: .abbreviated, time: .shortened))。包含 \(backup.favoriteIDs.count) 个收藏和 \(backup.events.count) 条自建日程。\(semesterNotice)设置与收藏会被替换，日程会合并并保留本机已有记录。"
            }
        }
    }

    init(environment: AppEnvironment) {
        self.environment = environment
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    deinit {
        loadTask?.cancel()
        operation?.cancel()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "WebDAV 备份"
        navigationItem.largeTitleDisplayMode = .never
        view.backgroundColor = .systemGroupedBackground
        buildForm()
        observe()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if isMovingFromParent || isBeingDismissed || navigationController?.isBeingDismissed == true {
            operation?.cancel()
            loadTask?.cancel()
        }
    }

    private func observe() {
        let scope = withObservationTracking { currentScope } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.observe() }
        }
        if scope != observedScope {
            observedScope = scope
            loadTask?.cancel()
            loadTask = Task { [weak self] in await self?.loadConnection() }
        }
        updateControls()
    }

    private func buildForm() {
        configure(addressField, label: "HTTPS 文件夹地址", placeholder: "https://dav.example.com/lumen/",
                  content: .URL, keyboard: .URL, returnKey: .next)
        configure(usernameField, label: "WebDAV 用户名", content: .username, returnKey: .next)
        configure(passwordField, label: "WebDAV 密码或应用专用密码", content: .password, returnKey: .done)
        passwordField.isSecureTextEntry = true

        progressRow.axis = .horizontal
        progressRow.alignment = .center
        progressRow.spacing = 8
        progressRow.addArrangedSubview(progress)
        progressRow.addArrangedSubview(label("正在与 WebDAV 通信…"))
        for (view, color) in [(information, UIColor.secondaryLabel), (failure, .systemRed)] {
            view.font = .preferredFont(forTextStyle: .footnote)
            view.adjustsFontForContentSizeCategory = true
            view.numberOfLines = 0
            view.textColor = color
        }

        let connection = group("WebDAV 连接", views: [addressField, usernameField, passwordField, save],
            footer: "请使用你已有权限的文件夹。连接信息保存在本机钥匙串。")
        let operations = group("手动备份与恢复", views: [upload, restoreButton, progressRow, information, failure],
            footer: "备份包含首页与课表设置、服务收藏和本机自建日程。多学期校准需要支持多学期的版本才能恢复，请先更新其他设备上的应用。备份通过 HTTPS 写入所选文件夹中的 JSON 文件，服务器可读取其中的内容。")
        let content = UIStackView(arrangedSubviews: [connection, operations, remove])
        content.axis = .vertical
        content.spacing = 18
        content.translatesAutoresizingMaskIntoConstraints = false
        let scroll = UIScrollView()
        scroll.keyboardDismissMode = .interactive
        scroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)
        scroll.addSubview(content)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            content.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 20),
            content.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -20),
            content.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 20),
            content.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -20),
            content.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -40)
        ])
    }

    private func configure(_ field: UITextField, label: String, placeholder: String? = nil,
                           content: UITextContentType, keyboard: UIKeyboardType = .default, returnKey: UIReturnKeyType) {
        field.accessibilityLabel = label
        field.placeholder = placeholder ?? label
        field.borderStyle = .roundedRect
        field.textContentType = content
        field.keyboardType = keyboard
        field.returnKeyType = returnKey
        field.autocapitalizationType = .none
        field.autocorrectionType = .no
        field.spellCheckingType = .no
        field.font = .preferredFont(forTextStyle: .body)
        field.adjustsFontForContentSizeCategory = true
        field.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        field.delegate = self
        field.addAction(UIAction { [weak self] _ in self?.updateControls() }, for: .editingChanged)
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        if textField === addressField { usernameField.becomeFirstResponder() }
        else if textField === usernameField { passwordField.becomeFirstResponder() }
        else { textField.resignFirstResponder() }
        return true
    }

    private func button(_ title: String, icon: String? = nil, tint: UIColor? = nil, action: @escaping () -> Void) -> UIButton {
        var style = UIButton.Configuration.tinted()
        style.title = title
        style.image = icon.flatMap { UIImage(systemName: $0) }
        style.imagePadding = 8
        style.titleLineBreakMode = .byWordWrapping
        style.baseForegroundColor = tint
        let button = UIButton(configuration: style)
        button.addAction(UIAction { _ in action() }, for: .primaryActionTriggered)
        button.contentHorizontalAlignment = .leading
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        return button
    }

    private func label(_ text: String, style: UIFont.TextStyle = .footnote, color: UIColor = .secondaryLabel) -> UILabel {
        let label = UILabel()
        label.text = text
        label.textColor = color
        label.font = .preferredFont(forTextStyle: style)
        label.adjustsFontForContentSizeCategory = true
        label.numberOfLines = 0
        return label
    }

    private func group(_ name: String, views: [UIView], footer: String) -> UIStackView {
        let title = label(name, style: .headline, color: .label)
        title.accessibilityTraits.insert(.header)
        let group = UIStackView(arrangedSubviews: [title] + views + [label(footer)])
        group.axis = .vertical
        group.spacing = 8
        return group
    }

    private func updateControls() {
        let busy = operation != nil
        let canModify = owner != nil && owner == currentScope && !busy && pending == nil
        for field in [addressField, usernameField, passwordField] { field.isEnabled = !busy && pending == nil }
        save.isEnabled = canModify
        upload.isEnabled = canModify && hasSavedDraft
        restoreButton.isEnabled = upload.isEnabled
        remove.isHidden = configuration == nil
        remove.isEnabled = canModify
        progressRow.isHidden = !busy
        if busy { progress.startAnimating() } else { progress.stopAnimating() }
        information.text = message
        information.isHidden = message == nil
        failure.text = errorMessage
        failure.isHidden = errorMessage == nil
    }

    private func presentConfirmation(_ change: Confirmation) {
        guard viewIfLoaded?.window != nil, presentedViewController == nil else {
            pending = nil
            updateControls()
            return
        }
        let alert = UIAlertController(title: change.title, message: change.detail, preferredStyle: .alert)
        switch change.action {
        case .upload:
            alert.addAction(UIAlertAction(title: "覆盖备份", style: .destructive) { [weak self] _ in self?.confirm(change) })
        case .restore:
            alert.addAction(UIAlertAction(title: "恢复并合并日程", style: .default) { [weak self] _ in self?.confirm(change) })
        }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel) { [weak self] _ in
            self?.pending = nil
            self?.confirmation = nil
            self?.updateControls()
        })
        confirmation = alert
        present(alert, animated: true)
    }

    private var currentScope: AccountScope? {
        guard environment.session.phase == .loggedIn, let user = environment.session.user else { return nil }
        let key = user.sid.isEmpty ? user.uid : user.sid
        return key.isEmpty ? nil : AccountScope(account: key, epoch: environment.session.requestEpoch)
    }

    private var hasSavedDraft: Bool {
        guard let configuration, owner == currentScope else { return false }
        return configuration.collectionURL.absoluteString == address
            && configuration.username == username && configuration.password == password
    }

    private func loadConnection() async {
        operation?.cancel()
        owner = nil
        configuration = nil
        address = ""
        username = ""
        password = ""
        pending = nil
        confirmation?.dismiss(animated: false)
        confirmation = nil
        message = nil
        errorMessage = nil
        updateControls()
        guard let scope = currentScope else { return }
        await environment.repository.ensureLoadedForCurrentUser()
        guard !Task.isCancelled, scope == currentScope, environment.repository.hasCurrentLiveActivityAccount else { return }
        owner = scope
        defer { updateControls() }
        do {
            if let saved = try WebDAVConfigurationStore.load(account: scope.account) { use(saved) }
        } catch { errorMessage = error.localizedDescription }
    }

    private func saveConnection() {
        guard let owner, owner == currentScope else { return }
        report {
            let saved = try WebDAVConfiguration(collectionURL: address, username: username, password: password)
            try WebDAVConfigurationStore.save(saved, account: owner.account)
            use(saved)
            message = "已保存 WebDAV 连接。"
        }
    }

    private func use(_ saved: WebDAVConfiguration) {
        configuration = saved
        address = saved.collectionURL.absoluteString
        username = saved.username
        password = saved.password
    }

    private func clearConnection() {
        guard let owner, owner == currentScope else { return }
        report {
            try WebDAVConfigurationStore.clear(account: owner.account)
            configuration = nil
            address = ""
            username = ""
            password = ""
            message = "已移除此设备的连接。"
        }
    }

    private func report(_ action: () throws -> Void) {
        message = nil
        errorMessage = nil
        do { try action() } catch { errorMessage = error.localizedDescription }
        updateControls()
    }

    private func requireCurrent(_ scope: AccountScope) throws {
        try Task.checkCancellation()
        guard owner == scope, currentScope == scope, environment.repository.hasCurrentLiveActivityAccount else {
            throw PersonalBackup.BackupError.accountChanged
        }
    }

    private func run(_ action: @escaping @MainActor (AccountScope) async throws -> Void) {
        guard operation == nil, let scope = currentScope else { return }
        message = nil
        errorMessage = nil
        operation = Task { [self] in
            defer {
                operation = nil
                updateControls()
                if let change = pending, change.scope == currentScope { presentConfirmation(change) }
            }
            do {
                try requireCurrent(scope)
                try await action(scope)
            } catch is CancellationError {
                // The page or its campus session is no longer current.
            } catch {
                if !Task.isCancelled, scope == currentScope {
                    errorMessage = error.localizedDescription
                }
            }
        }
        view.endEditing(true)
        updateControls()
    }

    private func prepareUpload() {
        guard let configuration, hasSavedDraft else { return }
        run { [self] scope in
            let data = try backup(for: scope).encoded()
            let client = WebDAVBackupClient()
            let remote = try await client.download(using: configuration)
            try requireCurrent(scope)
            if let remote {
                let condition: WebDAVBackupClient.UploadCondition = remote.etag.map { .matching($0) } ?? .replace
                pending = Confirmation(scope: scope, action: .upload(configuration, data, condition))
            } else {
                try await client.upload(data, using: configuration, condition: .createOnly)
                try requireCurrent(scope)
                message = "已备份到 WebDAV。"
            }
        }
    }

    private func prepareRestore() {
        guard let configuration, hasSavedDraft else { return }
        run { [self] scope in
            let remote = try await WebDAVBackupClient().download(using: configuration)
            try requireCurrent(scope)
            guard let remote else {
                message = "该 WebDAV 文件夹中还没有备份。"
                return
            }
            pending = Confirmation(scope: scope, action: .restore(try PersonalBackup.decode(remote.data)))
        }
    }

    private func confirm(_ change: Confirmation) {
        pending = nil
        confirmation = nil
        run { [self] scope in
            guard change.scope == scope else { throw PersonalBackup.BackupError.accountChanged }
            switch change.action {
            case let .upload(configuration, data, condition):
                try await WebDAVBackupClient().upload(data, using: configuration, condition: condition)
                try requireCurrent(scope)
                message = "已更新 WebDAV 备份。"
            case .restore(let backup):
                try restore(backup, for: scope)
                message = "已恢复个人设置、个人学期校准、收藏和自建日程。"
            }
        }
    }

    private func backup(for scope: AccountScope) throws -> PersonalBackup {
        try requireCurrent(scope)
        let repository = environment.repository
        let semesterSettings = environment.repository.semesterSettings
        guard repository.planner.isActive(for: scope.account),
              semesterSettings.isActive(for: scope.account) else { throw PersonalBackup.BackupError.accountChanged }
        let semesters = semesterSettings.configurations
        let settings = PersonalBackup.Settings(
            quickServiceCount: HomeQuickServiceCount.normalized(quickServiceCount),
            campus: repository.campusOverride?.rawValue,
            semester: semesters.last,
            semesters: semesters.count > 1 ? semesters : nil,
            smartHolidays: repository.holidays.enabled,
            schoolDayOverrides: repository.holidays.overrides,
            replacementDays: repository.holidays.replacementDates
        )
        let events = repository.planner.events.filter { $0.kind == "custom" && $0.deletable }
        return PersonalBackup(settings: settings, favoriteIDs: repository.favorites.ids, events: events)
    }

    private func restore(_ backup: PersonalBackup, for scope: AccountScope) throws {
        try requireCurrent(scope)
        let repository = environment.repository
        let planner = repository.planner
        let semesterSettings = environment.repository.semesterSettings
        guard planner.isActive(for: scope.account),
              semesterSettings.isActive(for: scope.account) else { throw PersonalBackup.BackupError.accountChanged }
        let previousSemesters = semesterSettings.configurations
        guard semesterSettings.restore(backup.settings.personalSemesters) else {
            throw PersonalBackup.BackupError.semesterRestoreFailed
        }
        do { try planner.restore(backup.mergingEvents(into: planner.events)) }
        catch {
            _ = semesterSettings.restore(previousSemesters)
            throw PersonalBackup.BackupError.localWriteFailed
        }
        let settings = backup.settings
        quickServiceCount = settings.quickServiceCount
        repository.setCampusOverride(settings.campus.flatMap(Campus.init(rawValue:)))
        repository.favorites.restore(ids: backup.favoriteIDs)
        repository.holidays.restore(enabled: settings.smartHolidays, overrides: settings.schoolDayOverrides,
                                    replacementDates: settings.replacementDays)
    }
}

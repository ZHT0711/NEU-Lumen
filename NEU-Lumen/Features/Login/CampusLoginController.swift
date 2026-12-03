import Observation
import UIKit

@MainActor
final class CampusLoginController: UIViewController, UITextFieldDelegate {
    private let environment: AppEnvironment
    private let username = UITextField()
    private let password = UITextField()
    private let graphicCode = UITextField()
    private let smsCode = UITextField()
    private let keepLogin = UISwitch()
    private let captcha = UIImageView()
    private let captchaSpinner = UIActivityIndicatorView(style: .medium)
    private let credentials = UIStackView()
    private let verification = UIStackView()
    private let loginError = UILabel()
    private let verificationError = UILabel()
    private let login = UIButton(type: .system)
    private let verify = UIButton(type: .system)
    private let web = UIButton(type: .system)
    private var smsRequested = false
    private var isSubmittingLogin = false
    private var isVerifying = false
    private var isLoadingCaptcha = false
    private var needsSecondAuth = false
    private var challenge = UUID()

    init(environment: AppEnvironment) {
        self.environment = environment
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGroupedBackground
        view.tintColor = AppTheme.tintColor
        buildContents()
        username.text = environment.session.rememberedUsername
        observeSession()
    }

    private func observeSession() {
        let (phase, secondAuth, error) = withObservationTracking {
            let session = environment.session
            return (session.phase, session.needsSecondAuth, session.lastError)
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.observeSession() }
        }
        loginError.text = error
        loginError.isHidden = error == nil
        if needsSecondAuth != secondAuth {
            needsSecondAuth = secondAuth
            challenge = UUID()
            smsRequested = false
            isLoadingCaptcha = false
            isVerifying = false
            verificationError.text = nil
            graphicCode.text = nil
            smsCode.text = nil
            captcha.image = nil
            view.endEditing(true)
            if secondAuth { reloadCaptcha() }
        }
        credentials.isHidden = secondAuth
        verification.isHidden = !secondAuth
        login.isHidden = secondAuth
        renderControls(loggingIn: phase == .loggingIn)
    }

    private func buildContents() {
        configure(username, "学号 / 工号", type: .username, keyboard: .asciiCapable, next: true)
        configure(password, "密码", type: .password, keyboard: .default)
        password.isSecureTextEntry = true
        configure(graphicCode, "图形码", type: nil, keyboard: .asciiCapable)
        graphicCode.autocapitalizationType = .allCharacters
        configure(smsCode, "短信验证码", type: .oneTimeCode, keyboard: .numberPad)
        keepLogin.isOn = true
        keepLogin.accessibilityLabel = "保持登录"
        keepLogin.accessibilityHint = "凭据加密保存到本机钥匙串，用于自动续登"

        let showPassword = makeButton("显示密码", symbol: "eye") { [weak self] in self?.togglePassword() }
        let passwordRow = UIStackView(arrangedSubviews: [password, showPassword])
        passwordRow.spacing = 8
        passwordRow.alignment = .center
        showPassword.setContentHuggingPriority(.required, for: .horizontal)
        let keepCaption = makeStack([
            label("保持登录", style: .body),
            label("凭据加密保存到本机钥匙串，重启自动续登", style: .caption1, color: .secondaryLabel)
        ], spacing: 3)
        let keepRow = UIStackView(arrangedSubviews: [keepCaption, keepLogin])
        keepRow.spacing = 12
        keepRow.alignment = .center
        keepLogin.setContentHuggingPriority(.required, for: .horizontal)
        configureCard(credentials, [username, passwordRow, keepRow])

        captcha.contentMode = .scaleAspectFit
        captcha.accessibilityLabel = "登录图形码"
        captcha.isAccessibilityElement = true
        captchaSpinner.hidesWhenStopped = true
        let reload = makeButton("刷新图形码", symbol: "arrow.clockwise") { [weak self] in self?.reloadCaptcha() }
        let imageRow = UIStackView(arrangedSubviews: [captcha, captchaSpinner, reload])
        imageRow.spacing = 8
        imageRow.alignment = .center
        captcha.heightAnchor.constraint(equalToConstant: 42).isActive = true
        captcha.setContentHuggingPriority(.defaultLow, for: .horizontal)
        reload.setContentHuggingPriority(.required, for: .horizontal)
        configureError(verificationError)
        configureButton(verify, title: "发送短信验证码", primary: true)
        verify.addAction(UIAction { [weak self] _ in self?.verifyCode() }, for: .primaryActionTriggered)
        let restart = makeButton("返回重新登录") { [weak self] in self?.environment.session.cancelSecondAuth() }
        configureCard(verification, [
            label("新设备短信验证", style: .headline),
            label("先输入图形码获取短信，再填写收到的验证码。", style: .footnote, color: .secondaryLabel),
            imageRow, graphicCode, smsCode, verify, verificationError, restart
        ])

        configureError(loginError)
        configureButton(login, title: "登录", primary: true)
        login.addAction(UIAction { [weak self] _ in self?.submitLogin() }, for: .primaryActionTriggered)
        configureButton(web, title: "浏览器方式登录（校外推荐）", symbol: "safari")
        web.addAction(UIAction { [weak self] _ in self?.openWebLogin() }, for: .primaryActionTriggered)

        let scroll = UIScrollView()
        scroll.keyboardDismissMode = .interactive
        scroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)
        let stack = makeStack([header(), credentials, verification, loginError, login, web,
            label("使用东北大学统一身份认证（CAS）登录", style: .footnote, color: .secondaryLabel, centered: true)], spacing: 18)
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(stack)
        let preferredWidth = stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -48)
        preferredWidth.priority = .defaultHigh
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
            scroll.contentLayoutGuide.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 32),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -24),
            stack.centerXAnchor.constraint(equalTo: scroll.frameLayoutGuide.centerXAnchor),
            stack.widthAnchor.constraint(lessThanOrEqualToConstant: 480),
            preferredWidth
        ])
    }

    private func header() -> UIView {
        let emblem = UIImageView(image: UIImage(named: "NEUEmblemDark")?.withRenderingMode(.alwaysTemplate))
        emblem.contentMode = .scaleAspectFit
        emblem.tintColor = AppTheme.interactiveTint
        emblem.widthAnchor.constraint(equalToConstant: 82).isActive = true
        emblem.heightAnchor.constraint(equalToConstant: 82).isActive = true
        let motto = UIImageView(image: UIImage(named: "NEUMotto"))
        motto.contentMode = .scaleAspectFit
        motto.heightAnchor.constraint(equalToConstant: 30).isActive = true
        motto.widthAnchor.constraint(equalToConstant: 190).isActive = true
        motto.isAccessibilityElement = true
        motto.accessibilityLabel = "校训：知行合一"
        let stack = makeStack([emblem, label("NEU-Lumen", style: .title1, centered: true),
            label("东北大学一号通门户", style: .subheadline, color: .secondaryLabel, centered: true), motto], spacing: 9)
        stack.alignment = .center
        return stack
    }

    private func makeStack(_ children: [UIView], spacing: CGFloat) -> UIStackView {
        let stack = UIStackView(arrangedSubviews: children)
        stack.axis = .vertical
        stack.spacing = spacing
        return stack
    }

    private func configureCard(_ stack: UIStackView, _ children: [UIView]) {
        stack.axis = .vertical
        stack.spacing = 12
        stack.isLayoutMarginsRelativeArrangement = true
        stack.directionalLayoutMargins = .init(top: 16, leading: 16, bottom: 16, trailing: 16)
        stack.backgroundColor = .secondarySystemGroupedBackground
        stack.layer.cornerRadius = 18
        children.forEach(stack.addArrangedSubview)
    }

    private func label(_ text: String, style: UIFont.TextStyle, color: UIColor = .label, centered: Bool = false) -> UILabel {
        let label = UILabel()
        label.text = text
        label.numberOfLines = 0
        label.font = .preferredFont(forTextStyle: style)
        label.adjustsFontForContentSizeCategory = true
        label.textColor = color
        label.textAlignment = centered ? .center : .natural
        return label
    }

    private func configureError(_ label: UILabel) {
        label.numberOfLines = 0
        label.font = .preferredFont(forTextStyle: .footnote)
        label.adjustsFontForContentSizeCategory = true
        label.textColor = .systemRed
        label.isHidden = true
    }

    private func configure(_ field: UITextField, _ hint: String, type: UITextContentType?, keyboard: UIKeyboardType,
                           next: Bool = false) {
        field.placeholder = hint
        field.accessibilityLabel = hint
        field.borderStyle = .roundedRect
        field.font = .preferredFont(forTextStyle: .body)
        field.adjustsFontForContentSizeCategory = true
        field.textContentType = type
        field.keyboardType = keyboard
        field.autocapitalizationType = .none
        field.autocorrectionType = .no
        field.returnKeyType = next ? .next : .go
        field.delegate = self
        field.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        field.addAction(UIAction { [weak self] _ in self?.renderControls() }, for: .editingChanged)
    }

    private func makeButton(_ title: String, symbol: String? = nil, action: @escaping () -> Void) -> UIButton {
        let button = UIButton(type: .system)
        configureButton(button, title: title, symbol: symbol)
        button.addAction(UIAction { _ in action() }, for: .primaryActionTriggered)
        return button
    }

    private func configureButton(_ button: UIButton, title: String, symbol: String? = nil, primary: Bool = false) {
        var configuration: UIButton.Configuration = primary ? .filled() : .tinted()
        configuration.title = title
        if let symbol { configuration.image = UIImage(systemName: symbol) }
        configuration.imagePadding = 7
        configuration.buttonSize = .large
        configuration.titleLineBreakMode = .byWordWrapping
        button.configuration = configuration
    }

    private func renderControls(loggingIn: Bool? = nil) {
        let busy = (loggingIn ?? (environment.session.phase == .loggingIn)) || isSubmittingLogin
        username.isEnabled = !busy
        password.isEnabled = !busy
        keepLogin.isEnabled = !busy
        login.isEnabled = !busy && !(username.text ?? "").isEmpty && !(password.text ?? "").isEmpty
        login.configuration?.showsActivityIndicator = busy
        login.configuration?.title = busy ? "登录中…" : "登录"
        web.isEnabled = !busy && !isVerifying
        smsCode.isHidden = !smsRequested
        graphicCode.isEnabled = !isVerifying && !smsRequested
        smsCode.isEnabled = !isVerifying
        verify.configuration?.showsActivityIndicator = isVerifying
        verify.configuration?.title = smsRequested ? "验证并登录" : "发送短信验证码"
        verify.isEnabled = !isVerifying && !isLoadingCaptcha && !(smsRequested ? smsCode.text ?? "" : graphicCode.text ?? "").isEmpty
        verificationError.isHidden = verificationError.text == nil
        if isLoadingCaptcha { captchaSpinner.startAnimating() } else { captchaSpinner.stopAnimating() }
    }

    private func togglePassword() {
        let saved = password.text
        password.isSecureTextEntry.toggle()
        password.text = saved
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        if textField === username { password.becomeFirstResponder() }
        else if textField === password { submitLogin() }
        else { verifyCode() }
        return false
    }

    private func submitLogin() {
        guard login.isEnabled, let username = username.text, let password = password.text else { return }
        view.endEditing(true)
        isSubmittingLogin = true
        renderControls()
        Task {
            _ = await environment.session.performLogin(username: username, password: password, keep: keepLogin.isOn)
            isSubmittingLogin = false
            renderControls()
        }
    }

    private func openWebLogin() {
        view.endEditing(true)
        let web = CampusWebLoginController(session: environment.session, rememberCredentials: keepLogin.isOn) { [environment] session in
            await environment.session.completeWebLogin(session)
        }
        present(UINavigationController(rootViewController: web), animated: true)
    }

    private func reloadCaptcha(preservingError: Bool = false) {
        guard needsSecondAuth, !isLoadingCaptcha, !isVerifying else { return }
        if !preservingError { verificationError.text = nil }
        smsRequested = false
        graphicCode.text = nil
        smsCode.text = nil
        captcha.image = nil
        isLoadingCaptcha = true
        renderControls()
        let request = challenge
        Task {
            do {
                let data = try await environment.session.client.fetchSecondAuthCaptcha()
                if challenge == request { captcha.image = UIImage(data: data) }
            } catch {
                if challenge == request { verificationError.text = NetworkError.from(error).message }
            }
            if challenge == request { isLoadingCaptcha = false; renderControls() }
        }
    }

    private func verifyCode() {
        guard needsSecondAuth, verify.isEnabled else { return }
        view.endEditing(true)
        isVerifying = true
        verificationError.text = nil
        renderControls()
        let request = challenge
        let submitting = smsRequested
        Task {
            do {
                if submitting {
                    let user = try await environment.session.client.submitSecondAuth(smsCode: smsCode.text ?? "")
                    guard challenge == request else { return }
                    environment.session.completeSecondAuth(username: username.text ?? "", password: password.text ?? "",
                                                           keep: keepLogin.isOn, user: user)
                } else {
                    try await environment.session.client.requestSecondAuthSMS(graphicCode: graphicCode.text ?? "")
                    if challenge == request { smsRequested = true }
                }
            } catch {
                guard challenge == request else { return }
                verificationError.text = NetworkError.from(error).message
                if submitting { smsCode.text = nil }
            }
            guard challenge == request else { return }
            isVerifying = false
            renderControls()
            if !submitting && !smsRequested { reloadCaptcha(preservingError: true) }
        }
    }
}

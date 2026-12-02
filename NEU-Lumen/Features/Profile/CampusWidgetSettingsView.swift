import Observation
import SwiftUI
import UIKit

struct CampusWidgetSettingsView: View {
    @Environment(AppEnvironment.self) private var environment

    var body: some View {
        WidgetSettingsPage(repository: environment.repository)
            .navigationTitle("小组件")
            .navigationBarTitleDisplayMode(.inline)
    }
}

private struct WidgetSettingsPage: UIViewControllerRepresentable {
    let repository: PortalRepository
    func makeUIViewController(context: Context) -> WidgetSettingsController { WidgetSettingsController(repository: repository) }
    func updateUIViewController(_ controller: WidgetSettingsController, context: Context) {}
}

private final class WidgetSettingsController: UITableViewController {
    private let repository: PortalRepository
    private let sharing = UISwitch()
    private var sharingError: String?

    init(repository: PortalRepository) {
        self.repository = repository
        super.init(style: .insetGrouped)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "WidgetSetting")
        sharing.accessibilityLabel = "显示个人课表和作业"
        sharing.isEnabled = CampusWidgetSnapshot.isSharingAvailable
        sharing.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.repository.setWidgetSharingEnabled(self.sharing.isOn)
        }, for: .valueChanged)
        observe()
        Task { [repository] in await repository.ensureLoadedForCurrentUser() }
    }

    private func observe() {
        let (enabled, error) = withObservationTracking {
            (repository.widgetSharingEnabled, repository.widgetSharingError)
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.observe() }
        }
        sharing.isOn = enabled
        sharingError = error
        tableView.reloadData()
    }

    override func numberOfSections(in tableView: UITableView) -> Int { 2 }
    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        section == 0 && sharingError != nil ? 2 : 1
    }
    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        section == 1 ? "添加小组件" : nil
    }
    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        guard section == 0 else { return nil }
        return CampusWidgetSnapshot.isSharingAvailable
            ? "打开应用并加载课表或作业后，小组件会读取本机摘要。锁屏上的显示受系统隐私设置控制。"
            : "当前安装签名没有小组件共享权限。你仍可以添加「校园入口」，从桌面打开校园服务。"
    }
    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "WidgetSetting", for: indexPath)
        var content = UIListContentConfiguration.cell()
        content.textProperties.numberOfLines = 0
        cell.accessoryView = nil
        cell.selectionStyle = .none
        if indexPath.section == 1 {
            content.text = "长按主屏幕空白处，选择编辑和添加小组件，搜索 NEU-Lumen。锁屏编辑器也可以添加「下一节课」。"
        } else if indexPath.row == 0 {
            content.text = "显示个人课表和作业"
            cell.accessoryView = sharing
        } else {
            content.secondaryText = sharingError
        }
        cell.contentConfiguration = content
        return cell
    }
}

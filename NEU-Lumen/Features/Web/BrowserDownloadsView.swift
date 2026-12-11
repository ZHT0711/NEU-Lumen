import SwiftUI
import UIKit

/// Tracks the active account at the application root.
@MainActor
struct BrowserDownloadCoordinator: View {
    @Environment(AppEnvironment.self) private var environment

    private struct Identity: Equatable {
        let account: String?
        let epoch: UUID
    }

    private var identity: Identity {
        let session = environment.session
        let account: String?
        if session.phase == .loggedIn, let user = session.user {
            let value = user.sid.isEmpty ? user.uid : user.sid
            account = value.isEmpty ? nil : value
        } else { account = nil }
        return Identity(account: account, epoch: session.requestEpoch)
    }

    var body: some View {
        Color.clear.frame(width: 0, height: 0)
            .onChange(of: identity, initial: true) { _, value in
                BrowserDownloadStore.shared.activate(account: value.account, epoch: value.epoch)
            }
            .accessibilityHidden(true)
    }
}

@MainActor
struct BrowserDownloadsView: UIViewControllerRepresentable {
    let store: BrowserDownloadStore
    var embedded = false
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> UIViewController {
        let controller = BrowserDownloadsController(store: store, embedded: embedded)
        controller.onClose = { dismiss() }
        if embedded { return controller }
        return UINavigationController(rootViewController: controller)
    }

    func updateUIViewController(_ controller: UIViewController, context: Context) {
        let page = (controller as? UINavigationController)?.viewControllers.first ?? controller
        (page as? BrowserDownloadsController)?.onClose = { dismiss() }
    }
}

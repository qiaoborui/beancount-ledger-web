#if os(iOS)
import SwiftUI

/// The download of the built-in Linux, shared by every page that offers it,
/// so a download started in one place shows its progress in the others.
@MainActor
final class LedgerLinuxInstaller: ObservableObject {
    static let shared = LedgerLinuxInstaller()

    enum Phase: Equatable { case idle, working, failed(String) }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var isInstalled = LedgerLinuxMachine.shared.isInstalled

    func install() {
        guard phase != .working, !isInstalled else { return }
        phase = .working
        Task {
            do {
                try await LedgerLinuxMachine.shared.download()
                isInstalled = LedgerLinuxMachine.shared.isInstalled
                phase = .idle
            } catch {
                phase = .failed(error.localizedDescription)
            }
        }
    }

    /// After a reset, which removes the system.
    func refresh() { isInstalled = LedgerLinuxMachine.shared.isInstalled }
}

/// What a Linux page shows before the system is downloaded: what it is, what
/// the download costs, and the button. Nothing is downloaded until it is
/// tapped.
struct LedgerLinuxInstallCard: View {
    @ObservedObject private var installer = LedgerLinuxInstaller.shared

    var body: some View {
        LedgerSetupCardHost(card: LedgerUISetupCard(id: "ledger-linux-install-card", items: items, spacing: 10, padding: 14))
            .padding(16)
    }

    private var items: [LedgerUISetupItem] {
        let size = ByteCountFormatter.string(fromByteCount: LedgerLinuxMachine.rootfsApproximateBytes, countStyle: .file)
        let working = installer.phase == .working
        var items = [
            LedgerUISetupItem("head", LedgerUIPilotHead(symbol: "shippingbox", title: String(localized: "内置 Linux 还没有下载"))),
            LedgerUISetupItem("about", LedgerUISetupNote(
                text: String(localized: "下载后，Pilot 可以在一个只看得到本次对话草稿的 Alpine Linux 里运行命令和 Python 脚本，你也可以在终端里自己用。系统从 Alpine 官方镜像下载（约 \(size)），校验后在本机解包；之后用 apk 装软件包也需要联网。"),
                token: .secondary, side: 0)),
        ]
        if case let .failed(message) = installer.phase {
            items.append(LedgerUISetupItem("failure", LedgerUISetupNote(text: message, token: .expense, side: 0)))
        }
        items.append(LedgerUISetupItem("install", LedgerUIPilotGo(
            id: "ledger-linux-install", title: working ? String(localized: "正在下载并安装…") : String(localized: "下载并安装"), busy: working,
            tap: LedgerUIFormAction { installer.install() })))
        return items
    }
}

/// Shows `content` once the system is downloaded, the install card before.
struct LedgerLinuxInstallGate<Content: View>: View {
    @ObservedObject private var installer = LedgerLinuxInstaller.shared
    @ViewBuilder let content: () -> Content

    var body: some View {
        if installer.isInstalled {
            content()
        } else {
            ScrollView { LedgerLinuxInstallCard() }
                .background(BalancedPalette.page)
        }
    }
}
#endif

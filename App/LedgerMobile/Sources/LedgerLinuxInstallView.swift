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
        VStack(alignment: .leading, spacing: 10) {
            Label("内置 Linux 还没有下载", systemImage: "shippingbox")
                .balancedFont(size: LedgerType.body, weight: .semibold).foregroundStyle(BalancedPalette.ink)
            Text("下载后，Pilot 可以在一个只看得到本次对话草稿的 Alpine Linux 里运行命令和 Python 脚本，你也可以在终端里自己用。系统从 Alpine 官方镜像下载（约 \(ByteCountFormatter.string(fromByteCount: LedgerLinuxMachine.rootfsApproximateBytes, countStyle: .file))），校验后在本机解包；之后用 apk 装软件包也需要联网。")
                .balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if case let .failed(message) = installer.phase {
                Text(message).balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.expense)
            }
            Button {
                installer.install()
            } label: {
                if installer.phase == .working {
                    HStack(spacing: 8) { ProgressView(); Text("正在下载并安装…") }
                } else {
                    Text("下载并安装")
                }
            }
            .buttonStyle(.balanced(.primary))
            .disabled(installer.phase == .working)
            .accessibilityIdentifier("ledger-linux-install")
        }
        .ledgerCard(padding: 14)
        .padding(16)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("ledger-linux-install-card")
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

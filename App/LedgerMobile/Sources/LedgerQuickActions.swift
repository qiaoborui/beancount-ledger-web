#if os(iOS)
import SwiftUI
import UIKit

/// The menu on a long press of the app icon. Its items are the same
/// `ledger://` links as the 快捷入口 widget, handed to the session like any
/// other deep link, so a protected ledger still unlocks first.
@MainActor
final class LedgerQuickActionCenter: ObservableObject {
    static let shared = LedgerQuickActionCenter()

    /// The icon menu shows at most four items above the system ones: these
    /// three, and 演示模式 last.
    static let menu: [LedgerQuickLink] = [.agent, .record, .search]

    /// A link from the icon menu that the app has not opened yet.
    @Published var pending: URL?

    /// 演示模式 from the icon menu, not yet acted on: true to enter, false
    /// to leave. Handed to the session rather than a link, as entering
    /// needs no unlock and leaving asks for it itself.
    @Published var pendingDemo: Bool?

    static let enterDemoType = "com.qiaoborui.ledger.mobile.demo.enter"
    static let exitDemoType = "com.qiaoborui.ledger.mobile.demo.exit"

    /// The launch came from a link to Pilot (问 Pilot on a widget, the icon
    /// menu's item). SwiftUI hands the link itself over only after the first
    /// frame, so the shell reads this to open on the assistant rather than
    /// on 概览.
    private(set) var launchOpensAgent = false

    func noteLaunch(_ links: [URL]) {
        launchOpensAgent = links.contains { LedgerExternalRoute.parse($0)?.opensAgent == true }
    }

    /// Dynamic rather than Info.plist items, so the titles follow the app's
    /// language from `String(localized:)`.
    /// `inDemo` swaps 演示模式 for 退出演示模式 while the demo is open, so
    /// whoever was shown it can leave from the Home Screen too. A build
    /// without the demo ledger offers neither.
    func installShortcutItems(inDemo: Bool) {
        var items = Self.menu.map { link in
            UIApplicationShortcutItem(
                type: link.shortcutType,
                localizedTitle: link.title,
                localizedSubtitle: nil,
                icon: UIApplicationShortcutIcon(systemImageName: link.systemImage),
                userInfo: nil
            )
        }
        if LedgerDemoMode.bundled != nil {
            items.append(UIApplicationShortcutItem(
                type: inDemo ? Self.exitDemoType : Self.enterDemoType,
                localizedTitle: inDemo ? String(localized: "退出演示模式") : String(localized: "演示模式"),
                localizedSubtitle: inDemo ? nil : String(localized: "用虚构的账本和 AI 记录展示全部功能"),
                icon: UIApplicationShortcutIcon(systemImageName: "theatermasks"),
                userInfo: nil
            ))
        }
        UIApplication.shared.shortcutItems = items
    }

    @discardableResult
    func handle(_ item: UIApplicationShortcutItem) -> Bool {
        switch item.type {
        case Self.enterDemoType: pendingDemo = true
        case Self.exitDemoType: pendingDemo = false
        default:
            guard let link = LedgerQuickLink(shortcutType: item.type) else { return false }
            pending = link.url
        }
        return true
    }
}

/// Receives the icon menu's item: at launch in the connection options, and
/// while running through `performActionFor`. SwiftUI keeps its own window
/// management; this delegate only adds these two callbacks.
@MainActor
final class LedgerSceneDelegate: NSObject, UIWindowSceneDelegate {
    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        let item = connectionOptions.shortcutItem
        let iconLink = item.flatMap { LedgerQuickLink(shortcutType: $0.type)?.url }
        LedgerQuickActionCenter.shared.noteLaunch(connectionOptions.urlContexts.map(\.url) + [iconLink].compactMap { $0 })
        if let item {
            LedgerQuickActionCenter.shared.handle(item)
        }
    }

    func windowScene(
        _ windowScene: UIWindowScene,
        performActionFor shortcutItem: UIApplicationShortcutItem,
        completionHandler: @escaping (Bool) -> Void
    ) {
        completionHandler(LedgerQuickActionCenter.shared.handle(shortcutItem))
    }
}

extension LedgerBackgroundAppDelegate {
    @MainActor
    func application(
        _ application: UIApplication,
        configurationForConnecting connectingSceneSession: UISceneSession,
        options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: nil, sessionRole: connectingSceneSession.role)
        configuration.delegateClass = LedgerSceneDelegate.self
        return configuration
    }
}

/// The camera behind 拍照 in the assistant's attach menu, which is only
/// offered where `isAvailable` is true.
struct LedgerCameraPicker: UIViewControllerRepresentable {
    /// Asked once: the check loads the camera stack and took tens of
    /// milliseconds each time the Pilot composer was drawn (its attach menu
    /// reads it), and whether the device has a camera does not change.
    static let isAvailable: Bool = UIImagePickerController.isSourceTypeAvailable(.camera)

    let onCapture: (Data) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.cameraCaptureMode = .photo
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: UIImagePickerController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    @MainActor
    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let parent: LedgerCameraPicker
        init(_ parent: LedgerCameraPicker) { self.parent = parent }

        func imagePickerController(
            _ picker: UIImagePickerController,
            didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
        ) {
            if let image = info[.originalImage] as? UIImage, let data = image.jpegData(compressionQuality: 0.85) {
                parent.onCapture(data)
            }
            parent.dismiss()
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            parent.dismiss()
        }
    }
}
#endif

#if os(iOS)
import SwiftUI
import UIKit

extension LedgerTextSize {
    var title: String {
        switch self {
        case .smaller: String(localized: "较小")
        case .standard: String(localized: "标准")
        case .larger: String(localized: "较大")
        case .largest: String(localized: "更大")
        }
    }

    var contentSizeCategory: UIContentSizeCategory {
        switch self {
        case .smaller: .medium
        case .standard: .large
        case .larger: .extraLarge
        case .largest: .extraExtraLarge
        }
    }

    var dynamicTypeSize: DynamicTypeSize {
        switch self {
        case .smaller: .medium
        case .standard: .large
        case .larger: .xLarge
        case .largest: .xxLarge
        }
    }
}

extension UIContentSizeCategory {
    /// The place on the ladder `LedgerTextSize` counts on.
    var ledgerLadderIndex: Int {
        let ladder: [UIContentSizeCategory] = [.extraSmall, .small, .medium, .large, .extraLarge, .extraExtraLarge,
                                               .extraExtraExtraLarge]
        if let index = ladder.firstIndex(of: self) { return index }
        return isAccessibilityCategory ? ladder.count : 3
    }
}

/// The size the app's own type scales to (`BalancedTypeScale`, the
/// assistant's UIKit rows): the chosen one, or nil for the system's. Set on
/// the main thread by `LedgerTextSizeCenter`; read wherever a font is made.
enum LedgerTextSizeOverride {
    nonisolated(unsafe) static var traits: UITraitCollection? {
        didSet { ratio = traits.map { ratio(for: $0.preferredContentSizeCategory) } }
    }
    /// The chosen size against 标准, as body text grows on iOS (17pt at
    /// Large). Fonts scale by this when a size is chosen, rather than asking
    /// `UIFontMetrics` with a made-up trait collection: on a Mac that path
    /// read the accessibility settings during a view's body and crashed.
    nonisolated(unsafe) private(set) static var ratio: CGFloat?

    private static func ratio(for category: UIContentSizeCategory) -> CGFloat {
        switch category {
        case .extraSmall: 14.0 / 17
        case .small: 15.0 / 17
        case .medium: 16.0 / 17
        case .extraLarge: 19.0 / 17
        case .extraExtraLarge: 21.0 / 17
        case .extraExtraExtraLarge: 23.0 / 17
        default: 1
        }
    }

    static func scaledValue(_ value: CGFloat, style: UIFont.TextStyle) -> CGFloat {
        if let ratio { return (value * ratio).rounded(.toNearestOrEven) }
        return UIFontMetrics(forTextStyle: style).scaledValue(for: value)
    }

    /// How much body text has grown, 1 at the standard size.
    static var growth: CGFloat { scaledValue(17, style: .body) / 17 }
    /// Text is at one of the accessibility sizes.
    static var isLarge: Bool { growth > 1.5 }

    static func scaledFont(_ font: UIFont, style: UIFont.TextStyle) -> UIFont {
        if let ratio { return font.withSize((font.pointSize * ratio).rounded(.toNearestOrEven)) }
        return UIFontMetrics(forTextStyle: style).scaledFont(for: font)
    }
}

/// 文字与界面大小: holds the chosen size, keeps it in the defaults, and puts
/// it on every window as its content size category, so SwiftUI's text
/// styles and `@ScaledMetric`, UIKit's preferred fonts and the app's own
/// scaled type all follow it at once, without a relaunch.
@MainActor
final class LedgerTextSizeCenter: ObservableObject {
    static let shared = LedgerTextSizeCenter()

    static var isMac: Bool { LedgerMacTitlebar.isMac }
    /// Offered on a Mac and an iPad; a phone keeps the system's Dynamic Type.
    static var isOffered: Bool { UIDevice.current.userInterfaceIdiom != .phone }

    /// nil follows the system (never on a Mac).
    @Published private(set) var selection: LedgerTextSize?
    private let defaults: UserDefaults
    /// The system's size, read once and on its change notification rather
    /// than inside view or menu bodies: on a Mac that getter reads the
    /// accessibility settings' observable record, which crashed at launch
    /// when SwiftUI asked for it while building the menu bar.
    private var systemCategoryIndex = 3
    private var systemSizeObserver: NSObjectProtocol?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let stored = Self.isOffered ? defaults.string(forKey: LedgerTextSize.defaultsKey) : LedgerTextSize.systemValue
        selection = Self.isOffered ? LedgerTextSize.resolve(stored: stored, isMac: Self.isMac) : nil
        LedgerTextSizeOverride.traits = selection.map { UITraitCollection(preferredContentSizeCategory: $0.contentSizeCategory) }
        if selection == nil {
            Task { @MainActor [weak self] in self?.readSystemSize() }
            systemSizeObserver = NotificationCenter.default.addObserver(forName: UIContentSizeCategory.didChangeNotification, object: nil,
                                                   queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.readSystemSize() }
            }
        }
    }

    private func readSystemSize() {
        let index = UIApplication.shared.preferredContentSizeCategory.ledgerLadderIndex
        if index != systemCategoryIndex {
            systemCategoryIndex = index
            objectWillChange.send()
        }
    }

    /// The size in effect, the system's included.
    var effective: LedgerTextSize {
        selection ?? LedgerTextSize.nearest(categoryIndex: systemCategoryIndex)
    }

    var canGrow: Bool { Self.isOffered && effective.canGrow }
    var canShrink: Bool { Self.isOffered && effective.canShrink }

    func select(_ size: LedgerTextSize?) {
        guard Self.isOffered else { return }
        let size = Self.isMac ? size ?? LedgerTextSize.defaultSize(isMac: true) : size
        defaults.set(LedgerTextSize.stored(size), forKey: LedgerTextSize.defaultsKey)
        guard size != selection else { return }
        selection = size
        apply()
    }

    /// ⌘+ (1) and ⌘- (-1).
    func step(by delta: Int) {
        guard Self.isOffered else { return }
        select(LedgerTextSize.step(from: selection,
                                   systemCategoryIndex: systemCategoryIndex,
                                   by: delta))
    }

    /// ⌘0 实际大小: the default (较大 on a Mac, the system's elsewhere).
    func reset() {
        guard Self.isOffered else { return }
        defaults.removeObject(forKey: LedgerTextSize.defaultsKey)
        let size = LedgerTextSize.defaultSize(isMac: Self.isMac)
        guard size != selection else { return }
        selection = size
        apply()
    }

    /// Puts the size on every window of the app (and the type scale's
    /// override); a window made later gets it from `ledgerTextSize()`.
    func apply() {
        LedgerTextSizeOverride.traits = selection.map { UITraitCollection(preferredContentSizeCategory: $0.contentSizeCategory) }
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            for window in scene.windows { apply(to: window) }
        }
    }

    private func apply(to window: UIWindow) {
        // On a Mac a window's content size override crashes the app the next
        // time the accessibility settings are read (macOS 27, Catalyst). There
        // SwiftUI's `.dynamicTypeSize` and `LedgerTextSizeOverride.ratio`
        // carry the size; UIKit's own preferred fonts stay at the system's.
        #if targetEnvironment(macCatalyst)
        return
        #else
        if let selection {
            if window.traitOverrides.preferredContentSizeCategory != selection.contentSizeCategory {
                window.traitOverrides.preferredContentSizeCategory = selection.contentSizeCategory
            }
        } else if window.traitOverrides.contains(UITraitPreferredContentSizeCategory.self) {
            window.traitOverrides.remove(UITraitPreferredContentSizeCategory.self)
        }
        #endif
    }
}

private struct LedgerTextSizeModifier: ViewModifier {
    @ObservedObject private var center = LedgerTextSizeCenter.shared

    func body(content: Content) -> some View {
        // One range either way, so choosing 跟随系统 keeps the views (and
        // their state) rather than building the app again.
        content
            .dynamicTypeSize(center.selection.map { $0.dynamicTypeSize ... $0.dynamicTypeSize }
                ?? DynamicTypeSize.xSmall ... DynamicTypeSize.accessibility5)
            // ⌘= as well as the menu's ⌘+, since + is the shifted = on most
            // keyboards and Mac apps take either.
            .background {
                if LedgerTextSizeCenter.isOffered {
                    Button(String(localized: "放大")) { center.step(by: 1) }
                        .keyboardShortcut("=", modifiers: .command)
                        .frame(width: 0, height: 0)
                        .opacity(0)
                        .accessibilityHidden(true)
                }
            }
            // The window this is in may be new (another Mac window, or the
            // first): it takes the size too.
            .onAppear { center.apply() }
            .onChange(of: center.selection) { _, _ in center.apply() }
    }
}

extension View {
    /// The scene's root: the app's text size (`LedgerTextSizeCenter`).
    func ledgerTextSize() -> some View {
        modifier(LedgerTextSizeModifier())
    }
}

/// 放大 ⌘+, 缩小 ⌘-, 实际大小 ⌘0 in the menu bar's 显示 menu, as in a
/// Mac app; also on an iPad's keyboard.
struct LedgerTextSizeCommands: Commands {
    @ObservedObject var center = LedgerTextSizeCenter.shared

    var body: some Commands {
        CommandGroup(after: .toolbar) {
            if LedgerTextSizeCenter.isOffered {
                Button(String(localized: "放大")) { center.step(by: 1) }
                    .keyboardShortcut("+", modifiers: .command)
                    .disabled(!center.canGrow)
                Button(String(localized: "缩小")) { center.step(by: -1) }
                    .keyboardShortcut("-", modifiers: .command)
                    .disabled(!center.canShrink)
                Button(String(localized: "实际大小")) { center.reset() }
                    .keyboardShortcut("0", modifiers: .command)
                    .disabled(center.selection == LedgerTextSize.defaultSize(isMac: LedgerTextSizeCenter.isMac))
            }
        }
    }
}

/// The 显示 section's row in 设置: the steps as a segmented control, with
/// 跟随系统 beside them on an iPad.
struct LedgerTextSizePicker: View {
    @ObservedObject private var center = LedgerTextSizeCenter.shared

    private var binding: Binding<String> {
        Binding(get: { LedgerTextSize.stored(center.selection) },
                set: { center.select(LedgerTextSize(rawValue: $0)) })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("文字与界面大小")
                .balancedFont(size: LedgerType.body)
                .foregroundStyle(BalancedPalette.ink)
            Picker("文字与界面大小", selection: binding) {
                if !LedgerTextSizeCenter.isMac {
                    Text("跟随系统").tag(LedgerTextSize.systemValue)
                }
                ForEach(LedgerTextSize.allCases, id: \.self) { size in
                    Text(size.title).tag(size.rawValue)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .accessibilityIdentifier("settings-text-size")
            Text(LedgerTextSizeCenter.isMac ? String(localized: "也可在菜单栏「显示」中用 ⌘+、⌘- 和 ⌘0 调整。")
                : String(localized: "只改变本 App；跟随系统时使用系统的“文字大小”。"))
                .balancedFont(size: LedgerType.note, relativeTo: .caption)
                .foregroundStyle(BalancedPalette.meta)
        }
        .padding(.vertical, 4)
    }
}
#endif

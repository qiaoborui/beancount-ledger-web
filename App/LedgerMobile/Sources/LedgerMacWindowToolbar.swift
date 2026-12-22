#if os(iOS)
import SwiftUI
import UIKit

/// Where a page is shown, as far as the Mac window's toolbar cares: in the
/// window's split view, or in a sheet over it (which keeps its own bar).
enum LedgerMacWindowPlacement: Equatable {
    case unknown
    case window
    case sheet
}

extension LedgerMacTitlebar {
    /// On a Mac a root page in the window's split view names itself and puts
    /// its controls in the window's toolbar, in the sidebar button's row, and
    /// draws no bar of its own: one row, not two stacked ones (as Pilot).
    /// A pushed page and a sheet keep their own bar; so does an iPad.
    static func pageUsesWindowToolbar(isRoot: Bool, sizeClass: UserInterfaceSizeClass?,
                                      sidebarAvailable: Bool, placement: LedgerMacWindowPlacement) -> Bool {
        isMac && isRoot && sizeClass == .regular && sidebarAvailable && placement != .sheet
    }
}

extension LedgerMacToolbarButton {
    /// 记一笔 (⌘N), as the menu bar's: the shell's quick entry sheet.
    @MainActor static var record: LedgerMacToolbarButton {
        LedgerMacToolbarButton(id: "record", symbol: "plus", label: String(localized: "记一笔"),
                               action: { LedgerKeyboardCenter.shared.perform(.record) })
    }
}

/// The identity a page puts its toolbar under (`LedgerMacTitlebar.setPage`),
/// and whether it is on screen now. Used on the main thread only.
private final class LedgerMacToolbarOwner {
    var onScreen = false
}

/// Puts `page` in the Mac window's toolbar while the view is on screen in
/// the window (not in a sheet), and takes it away when the view leaves; nil
/// takes it away too. `placement` learns where the view is. A page that
/// replaces another puts its own in first or after; either way only the
/// one that put a page there takes it away, so nothing is left behind.
private struct LedgerMacWindowToolbarModifier: ViewModifier {
    let page: LedgerMacToolbarPage?
    @Binding var placement: LedgerMacWindowPlacement
    @State private var owner = LedgerMacToolbarOwner()

    private var published: LedgerMacToolbarPage? { placement == .window ? page : nil }

    func body(content: Content) -> some View {
        content
            .background {
                LedgerMacWindowProbe { found in
                    if placement != found { placement = found }
                }
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
            }
            .onAppear {
                owner.onScreen = true
                publish(published)
            }
            .onDisappear {
                owner.onScreen = false
                LedgerMacTitlebar.shared.setPage(nil, owner: owner)
            }
            .onChange(of: published) { _, page in publish(page) }
    }

    private func publish(_ page: LedgerMacToolbarPage?) {
        guard owner.onScreen else { return }
        LedgerMacTitlebar.shared.setPage(page, owner: owner)
    }
}

/// Finds whether the page is in a presented controller (a sheet) or in the
/// window's own hierarchy, once it is in a window.
private struct LedgerMacWindowProbe: UIViewRepresentable {
    let report: @MainActor (LedgerMacWindowPlacement) -> Void

    func makeUIView(context: Context) -> ProbeView {
        let view = ProbeView()
        view.report = report
        return view
    }

    func updateUIView(_ view: ProbeView, context: Context) {
        view.report = report
    }

    final class ProbeView: UIView {
        var report: (@MainActor (LedgerMacWindowPlacement) -> Void)?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil else { return }
            var responder: UIResponder? = next
            while let current = responder, !(current is UIViewController) { responder = current.next }
            guard let controller = responder as? UIViewController else { return }
            // Set for the controller's ancestors too: any of them presented.
            let placement: LedgerMacWindowPlacement = controller.presentingViewController == nil ? .window : .sheet
            // Not during the update that put the view in the window.
            Task { @MainActor [weak self] in self?.report?(placement) }
        }
    }
}

extension View {
    /// See `LedgerMacWindowToolbarModifier`. Does nothing but on a Mac.
    @ViewBuilder
    func ledgerMacWindowToolbar(_ page: LedgerMacToolbarPage?, placement: Binding<LedgerMacWindowPlacement>) -> some View {
        if LedgerMacTitlebar.isMac {
            modifier(LedgerMacWindowToolbarModifier(page: page, placement: placement))
        } else {
            self
        }
    }
}
#endif

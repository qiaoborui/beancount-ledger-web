#if os(iOS)
import SwiftUI
import UIKit
import XCTest
@testable import LedgerMobile

/// The drawer moves the page as layers only: opening it must not lay the
/// page out again at another size or with another safe area, which is what
/// made the SwiftUI drawer hitch.
@MainActor
final class LedgerAgentDrawerShellTests: XCTestCase {
    private final class Probe: ObservableObject {
        var sizes: [CGSize] = []
        var safeAreas: [EdgeInsets] = []
    }

    private struct Page: View {
        let probe: Probe

        var body: some View {
            GeometryReader { proxy in
                Color.white
                    .onAppear { record(proxy) }
                    .onChange(of: proxy.size) { _, _ in record(proxy) }
                    .onChange(of: proxy.safeAreaInsets) { _, _ in record(proxy) }
            }
        }

        private func record(_ proxy: GeometryProxy) {
            probe.sizes.append(proxy.size)
            probe.safeAreas.append(proxy.safeAreaInsets)
        }
    }

    private func spin(_ seconds: TimeInterval) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    /// Face ID passed, its sheet still going away: the scene is inactive and
    /// SwiftUI redacts the drawer for privacy, but the ledger is shown.
    func testDrawerIsNotPrivacyRedactedWhileAnUnlockRevealsTheInactiveScene() {
        let host: RedactionReasons = [.privacy, .placeholder]
        XCTAssertEqual(LedgerAgentDrawerController.drawerRedaction(host, revealsWhileInactive: true), .placeholder)
        XCTAssertEqual(LedgerAgentDrawerController.drawerRedaction(host, revealsWhileInactive: false), host)
        XCTAssertEqual(LedgerAgentDrawerController.drawerRedaction([], revealsWhileInactive: true), [])
    }

    func testOpeningMovesThePageWithoutLayingItOutAgain() throws {
        // In the host app's scene, so the page has a real safe area.
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        let controller = LedgerAgentDrawerController()
        let probe = Probe()
        controller.updateDrawer(key: 0, look: .init(active: true, redaction: 0)) { _, _ in AnyView(Color.gray) }
        controller.setPage(AnyView(Page(probe: probe)))
        controller.edgeOpens = true
        window.rootViewController = controller
        window.makeKeyAndVisible()
        spin(0.3)
        let sizes = probe.sizes.count
        let safeAreas = probe.safeAreas.count
        XCTAssertGreaterThan(sizes, 0)
        XCTAssertGreaterThan(probe.safeAreas.last?.top ?? 0, 0)

        controller.setOpen(true, animated: true)
        spin(0.8)
        XCTAssertTrue(controller.isOpen)
        controller.setOpen(false, animated: true)
        spin(0.8)
        XCTAssertFalse(controller.isOpen)

        XCTAssertEqual(probe.sizes.count, sizes, "the page was laid out at another size: \(probe.sizes)")
        XCTAssertEqual(probe.safeAreas.count, safeAreas, "the page's safe area changed: \(probe.safeAreas)")
        window.isHidden = true
    }

    /// CALL-8: a drawer built while the app was not in front is drawn with
    /// that environment's privacy redaction. Coming to the front redraws it
    /// while it is closed; an open one keeps what it shows until it closes.
    func testComingToTheFrontRedrawsAClosedDrawerAndWaitsForAnOpenOne() throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        let controller = LedgerAgentDrawerController()
        // The look each drawing of the drawer was made with.
        var drawn: [Bool] = []
        func hand(active: Bool) {
            let look = LedgerAgentDrawerLook(active: active, redaction: active ? 0 : RedactionReasons.privacy.rawValue)
            controller.updateDrawer(key: 0, look: look) { _, _ in
                drawn.append(active)
                return AnyView(Color.gray)
            }
        }
        hand(active: false)
        controller.setPage(AnyView(Color.white))
        window.rootViewController = controller
        window.makeKeyAndVisible()
        spin(0.3)

        controller.setOpen(true, animated: false)
        spin(0.2)
        XCTAssertEqual(drawn.last, false, "built with the look it was handed")

        hand(active: true)
        spin(0.2)
        XCTAssertEqual(drawn.last, false, "an open drawer keeps what it shows")

        controller.setOpen(false, animated: false)
        spin(0.2)
        XCTAssertEqual(drawn.last, true, "closing draws it with the newest look")

        hand(active: false)
        spin(0.2)
        XCTAssertEqual(drawn.last, false)
        hand(active: true)
        spin(0.2)
        XCTAssertEqual(drawn.last, true, "a closed drawer is drawn again when the app comes to the front")
        window.isHidden = true
    }

    /// IOS-80: the icon bar is drawn by the tabs shell, outside the assistant
    /// page; the drawer turns the page into a card, and the bar must take the
    /// card's transform instead of standing still over the drawer.
    func testTheIconBarTakesTheCardTransformWhileTheDrawerMoves() throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        let bar = UIView(frame: window.bounds)
        LedgerAgentPageCardChrome.shared.attach(tabBar: bar)
        defer {
            LedgerAgentPageCardChrome.shared.attach(tabBar: nil)
            window.isHidden = true
        }
        let controller = LedgerAgentDrawerController()
        controller.setPage(AnyView(Color.white))
        window.rootViewController = controller
        window.makeKeyAndVisible()
        spin(0.3)

        XCTAssertEqual(bar.transform, .identity)
        controller.setOpen(true, animated: false)
        XCTAssertGreaterThan(bar.transform.tx, 0, "the bar did not move with the page")
        XCTAssertLessThan(bar.transform.a, 1, "the bar did not take the card's scale")
        controller.setOpen(false, animated: false)
        XCTAssertEqual(bar.transform, .identity)
    }

    /// IOS-80 follow-up: the tabs shell hands the page the icon bar's row on
    /// top of the bottom safe area. The card is the screen, not the page, so
    /// it is still FlowDown's 20pt inside the *screen's* safe area: taken from
    /// the page's it was drawn back 64pt too far, ground bare under it.
    func testTheCardIgnoresTheTabsBarInThePagesSafeArea() throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true }
        let host = UIViewController()
        window.rootViewController = host
        window.makeKeyAndVisible()
        spin(0.1)
        host.additionalSafeAreaInsets.bottom = 64 // the bar's row, as the tabs shell adds it
        let bar = UIView(frame: window.bounds)
        LedgerAgentPageCardChrome.shared.attach(tabBar: bar)
        defer { LedgerAgentPageCardChrome.shared.attach(tabBar: nil) }
        let controller = LedgerAgentDrawerController()
        controller.setPage(AnyView(Color.white))
        host.addChild(controller)
        controller.view.frame = host.view.bounds
        host.view.addSubview(controller.view)
        controller.didMove(toParent: host)
        spin(0.2)

        let screen = window.safeAreaInsets
        XCTAssertEqual(controller.view.safeAreaInsets.bottom, screen.bottom + 64,
                       "the page must still clear the bar")
        controller.setOpen(true, animated: false)
        defer { controller.setOpen(false, animated: false) }

        let height = window.bounds.height
        let inset = LedgerAgentDrawerController.cardInset
        let scale = max(0.5, (height - screen.top - screen.bottom - inset * 2) / height)
        XCTAssertEqual(bar.transform.a, scale, accuracy: 0.001,
                       "the card took the bar's row for the screen's safe area")
        let bottom = height / 2 + scale * height / 2 + (screen.top - screen.bottom) / 2
        XCTAssertEqual(bottom, height - screen.bottom - inset, accuracy: 0.5,
                       "the card is not 20pt inside the screen's safe area")
    }

    /// A view that keeps what it made, to read where SwiftUI laid it out.
    /// SwiftUI requires representables to be value types; the box is the
    /// reference the test reads the made view back through.
    private struct BarRowProbe: UIViewRepresentable {
        final class Box { var view: UIView? }
        let box = Box()

        func makeUIView(context: Context) -> UIView {
            let view = UIView()
            box.view = view
            return view
        }

        func updateUIView(_ view: UIView, context: Context) {}

        func sizeThatFits(_ proposal: ProposedViewSize, uiView: UIView, context: Context) -> CGSize? {
            CGSize(width: 200, height: 44)
        }
    }

    /// IOS-80 follow-up: the bar sits on the home indicator's row. The tabs
    /// shell gives it that row itself (`TabsBarPlacement`), not the view's safe
    /// area: UIKit works a view's safe area out from where its frame lies, and
    /// the assistant's drawer moves the bar's whole view into a card — left to
    /// the safe area the bar dropped onto the card's edge.
    func testTheBarRowHoldsWhenItsViewIsMovedIntoACard() throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        let probe = BarRowProbe()
        let host = UIHostingController(rootView: TabsBarPlacement(bottom: 30) { probe })
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        spin(0.4)

        let row = try XCTUnwrap(probe.box.view)
        let before = row.convert(row.bounds, to: host.view)
        XCTAssertEqual(before.maxY, host.view.bounds.height - 30, accuracy: 0.5,
                       "the bar's row is not the one it was given")
        // What the assistant's drawer does to the bar's view.
        host.view.transform = CGAffineTransform(translationX: 200, y: -60).scaledBy(x: 0.85, y: 0.85)
        spin(0.2)
        XCTAssertEqual(row.convert(row.bounds, to: host.view).maxY, before.maxY, accuracy: 0.5,
                       "the bar was laid out again with the safe area its view left")
    }
}
#endif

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

    private final class Drawer: UIViewController, LedgerAgentDrawerContent {
        var insets: [UIEdgeInsets] = []
        var closings = 0
        func drawerInsetsChanged(_ insets: UIEdgeInsets) { self.insets.append(insets) }
        func drawerClosed() { closings += 1 }
    }

    private func spin(_ seconds: TimeInterval) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    /// Face ID passed, its sheet still going away: the scene is inactive but
    /// the ledger is shown, so the drawer names its conversations.
    func testConversationNamesHideOnlyWhileTheLedgerMayNotShow() {
        XCTAssertFalse(LedgerAgentHistoryController.redacts(active: true, revealing: false))
        XCTAssertFalse(LedgerAgentHistoryController.redacts(active: false, revealing: true))
        XCTAssertTrue(LedgerAgentHistoryController.redacts(active: false, revealing: false))
    }

    func testOpeningMovesThePageWithoutLayingItOutAgain() throws {
        // In the host app's scene, so the page has a real safe area.
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        let controller = LedgerAgentDrawerController()
        let probe = Probe()
        controller.setDrawerController(Drawer())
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

    /// The drawer's content is laid out in the screen's safe area, and told
    /// each time it has gone all the way in (a search in it is put away).
    func testTheDrawerIsGivenItsInsetsAndToldWhenItCloses() throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        let controller = LedgerAgentDrawerController()
        let drawer = Drawer()
        controller.setDrawerController(drawer)
        controller.setPage(AnyView(Color.white))
        window.rootViewController = controller
        window.makeKeyAndVisible()
        spin(0.3)

        controller.setOpen(true, animated: false)
        spin(0.2)
        XCTAssertGreaterThan(drawer.insets.last?.top ?? 0, 0, "no safe area handed to the drawer")
        XCTAssertEqual(drawer.closings, 0)
        controller.setOpen(false, animated: false)
        spin(0.2)
        XCTAssertEqual(drawer.closings, 1)
        window.isHidden = true
    }

    /// The drawer holds still under the page: the page slides off it to
    /// open and back over it to close.
    func testTheDrawerHoldsStillWhileThePageMoves() throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true }
        let controller = LedgerAgentDrawerController()
        let drawer = Drawer()
        controller.setDrawerController(drawer)
        controller.setPage(AnyView(Color.white))
        window.rootViewController = controller
        window.makeKeyAndVisible()
        spin(0.3)

        func assertStill(_ message: String) {
            for _ in 0..<5 {
                spin(0.06)
                let tx = drawer.view.layer.presentation()?.affineTransform().tx ?? 0
                XCTAssertEqual(tx, 0, accuracy: 0.001, message)
            }
        }
        controller.setOpen(true, animated: true)
        assertStill("the drawer moved while the page opened off it")
        spin(0.6)
        controller.setOpen(false, animated: true)
        assertStill("the drawer moved while the page closed over it")
        spin(0.6)
        XCTAssertFalse(controller.isOpen)
    }

    /// IOS-80: the icon bar is drawn by the tabs shell, outside the assistant
    /// page; the drawer slides the page aside, and the bar must take the
    /// page's transform instead of standing still over the drawer.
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
        XCTAssertEqual(bar.transform.a, 1, "the page is slid aside, never scaled")
        controller.setOpen(false, animated: false)
        XCTAssertEqual(bar.transform, .identity)
    }

    /// The page slides aside at full size: the tabs shell's extra bottom
    /// inset must not shrink or shift it, and it leaves 40pt on screen.
    func testThePageSlidesAsideAtFullSize() throws {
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

        controller.setOpen(true, animated: false)
        defer { controller.setOpen(false, animated: false) }

        XCTAssertEqual(bar.transform.a, 1, accuracy: 0.001, "the page was scaled")
        XCTAssertEqual(bar.transform.ty, 0, accuracy: 0.001, "the page moved up or down")
        XCTAssertEqual(bar.transform.tx, window.bounds.width - LedgerAgentDrawerController.cardShowing,
                       accuracy: 0.5, "the page does not leave 40pt on screen")
    }

    /// The page's corners are the screen's own, read from the device: a
    /// phone with a home indicator answers with rounded ones.
    func testThePagesCornersAreTheScreensOwn() throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIViewController()
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        let radius = LedgerAgentDrawerController.displayCornerRadius(of: scene.screen)
        if window.safeAreaInsets.bottom > 0 {
            XCTAssertGreaterThan(radius, 30, "a phone with a home indicator has rounded screen corners")
        }
        XCTAssertEqual(LedgerAgentDrawerController.displayCornerRadius(of: nil), 0)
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

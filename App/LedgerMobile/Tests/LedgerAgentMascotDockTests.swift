import XCTest
@testable import LedgerMobile

/// 豆豆's jump from the greeting to a reply's side.
@MainActor
final class LedgerAgentMascotDockTests: XCTestCase {
    private let greeting = CGRect(x: 153, y: 170, width: 96, height: 96)
    private let avatar = CGRect(x: 20, y: 191, width: 28, height: 28)

    private func pose(_ u: CGFloat, fadesIn: Bool = false) -> LedgerAgentMascotFlightPose {
        .at(u, from: greeting, to: avatar, drawn: 96, route: .toReply, fadesIn: fadesIn)
    }

    /// It leaves from the greeting's place at its size and lands on the
    /// avatar's at the avatar's, so neither end jumps when a place takes over.
    func testTheJumpStartsAndEndsOnThePlaces() {
        let start = pose(0), end = pose(1)
        XCTAssertEqual(start.center.x, greeting.midX, accuracy: 0.01)
        XCTAssertEqual(start.center.y, greeting.midY, accuracy: 0.01)
        XCTAssertEqual(start.scaleX, 1, accuracy: 0.001)
        XCTAssertEqual(start.scaleY, 1, accuracy: 0.001)
        XCTAssertEqual(end.center.x, avatar.midX, accuracy: 0.01)
        XCTAssertEqual(end.center.y, avatar.midY, accuracy: 0.01)
        XCTAssertEqual(end.scaleX, 28.0 / 96, accuracy: 0.001)
        XCTAssertEqual(end.scaleY, 28.0 / 96, accuracy: 0.001)
        XCTAssertEqual(end.lean, 0, accuracy: 0.001)
    }

    /// It crouches before it leaves, rises above both places in the air, and
    /// shrinks on the way.
    func testItCrouchesThenArcs() {
        let crouch = pose(0.14)
        XCTAssertLessThan(crouch.scaleY, crouch.scaleX)
        let middle = pose(0.49)
        XCTAssertLessThan(middle.center.y, min(greeting.midY, avatar.midY))
        XCTAssertLessThan(middle.scaleX, 1)
        XCTAssertGreaterThan(middle.scaleX, 28.0 / 96)
    }

    /// Out of a greeting the keyboard faded, it fades in as it goes.
    func testAHiddenGreetingFadesIn() {
        XCTAssertEqual(pose(0, fadesIn: true).opacity, 0, accuracy: 0.001)
        XCTAssertEqual(pose(0.5, fadesIn: true).opacity, 1, accuracy: 0.001)
        XCTAssertEqual(pose(0).opacity, 1, accuracy: 0.001)
    }
}

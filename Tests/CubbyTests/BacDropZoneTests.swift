import SwiftUI
import XCTest
@testable import Cubby

final class BacDropZoneTests: XCTestCase {
    private let total: CGFloat = 508    // largeur réelle de la zone dans le panneau

    // MARK: partage des cartes

    func testCardsShareEquallyAtRest() {
        let l = DropSplit.leftWidth(total: total, hovered: nil)
        XCTAssertEqual(l, (total - DropSplit.gap) / 2)
    }

    func testHoveredCardTakesSixtyPercent() {
        let usable = total - DropSplit.gap
        XCTAssertEqual(DropSplit.leftWidth(total: total, hovered: .bac), usable * 0.6, accuracy: 0.001)
        XCTAssertEqual(DropSplit.leftWidth(total: total, hovered: .shrink), usable * 0.4, accuracy: 0.001)
    }

    func testTinyWidthNeverGoesNegative() {
        XCTAssertEqual(DropSplit.leftWidth(total: 2, hovered: .bac), 0)
    }

    // MARK: carte visée (hystérésis)

    func testSideFromRestingPosition() {
        XCTAssertEqual(DropSplit.side(x: 10, total: total, current: nil), .bac)
        XCTAssertEqual(DropSplit.side(x: total - 10, total: total, current: nil), .shrink)
    }

    func testMiddleZoneKeepsCurrentCard() {
        // entre 40 % et 60 % de la largeur, la carte survolée reste la même
        for x in stride(from: total * 0.42, through: total * 0.58, by: 10) {
            XCTAssertEqual(DropSplit.side(x: x, total: total, current: .bac), .bac, "x = \(x)")
            XCTAssertEqual(DropSplit.side(x: x, total: total, current: .shrink), .shrink, "x = \(x)")
        }
    }

    func testCrossingTheDividerSwitches() {
        XCTAssertEqual(DropSplit.side(x: total * 0.65, total: total, current: .bac), .shrink)
        XCTAssertEqual(DropSplit.side(x: total * 0.35, total: total, current: .shrink), .bac)
    }

    // MARK: aimant

    func testLeanIsClamped() {
        let far = Magnet.lean(CGSize(width: 900, height: 900))
        XCTAssertEqual(far.offset.width, 4)
        XCTAssertEqual(far.offset.height, 2.5)
        XCTAssertEqual(far.degrees, 8)
        let left = Magnet.lean(CGSize(width: -900, height: -900))
        XCTAssertEqual(left.offset.width, -4)
        XCTAssertEqual(left.offset.height, -1)
        XCTAssertEqual(left.degrees, -8)
    }

    func testLeanFollowsCursorDirection() {
        let l = Magnet.lean(CGSize(width: 40, height: 20))
        XCTAssertGreaterThan(l.offset.width, 0)
        XCTAssertGreaterThan(l.offset.height, 0)
        XCTAssertGreaterThan(l.degrees, 0)
        let none = Magnet.lean(.zero)
        XCTAssertEqual(none.offset, .zero)
        XCTAssertEqual(none.degrees, 0)
    }

    func testPullIsStrongerWhenCloseAndSnaps() {
        let slot = CGPoint(x: 100, y: 100)
        let near = Magnet.pull(slot: slot, cursor: CGPoint(x: 120, y: 100))
        let far = Magnet.pull(slot: slot, cursor: CGPoint(x: 200, y: 100))
        XCTAssertGreaterThan(near.scale, far.scale, "le point de chute grossit à l'approche")
        XCTAssertEqual(far.scale, 1, accuracy: 0.001, "au-delà de 70 pt : pas de snap")
        // proportionnellement, le point de chute suit davantage un curseur proche
        XCTAssertGreaterThan(near.offset.width / 20, far.offset.width / 100)
    }

    func testPullNeverLeavesTheCard() {
        let p = Magnet.pull(slot: .zero, cursor: CGPoint(x: 400, y: 300))
        XCTAssertLessThanOrEqual(hypot(p.offset.width, p.offset.height), 18.001)
        XCTAssertGreaterThan(p.offset.width, 0)
        XCTAssertGreaterThan(p.offset.height, 0)
    }

    func testPullOnTopOfSlotIsStill() {
        let p = Magnet.pull(slot: CGPoint(x: 5, y: 5), cursor: CGPoint(x: 5, y: 5))
        XCTAssertEqual(p.offset, .zero)
        XCTAssertEqual(p.scale, 1.12, accuracy: 0.001)
    }

    func testSmoothstep() {
        XCTAssertEqual(Magnet.smooth(-1), 0)
        XCTAssertEqual(Magnet.smooth(0.5), 0.5)
        XCTAssertEqual(Magnet.smooth(2), 1)
    }

    // MARK: bordure convergente

    func testBorderEndsAtPointClosestToCursor() {
        let rect = CGRect(x: 0, y: 0, width: 300, height: 119)
        let focus = CGPoint(x: 150, y: 200)               // sous la carte → bas, au centre
        let path = ConvergingBorder(focus: focus).path(in: rect)
        var subs: [[CGPoint]] = []
        path.forEach { el in
            switch el {
            case .move(let p): subs.append([p])
            case .line(let p): subs[subs.count - 1].append(p)
            default: break
            }
        }
        let starts = subs.map { $0.first! }, ends = subs.map { $0.last! }
        XCTAssertEqual(starts.count, 2, "deux moitiés")
        for e in ends {
            XCTAssertEqual(e.x, 150, accuracy: 2.5)
            XCTAssertEqual(e.y, 118.25, accuracy: 0.5)
        }
        // elles partent toutes deux du point opposé (haut, au centre)
        for s in starts {
            XCTAssertEqual(s.x, 150, accuracy: 2.5)
            XCTAssertEqual(s.y, 0.75, accuracy: 0.5)
        }
    }

    func testBorderStaysInsideRect() {
        let rect = CGRect(x: 0, y: 0, width: 200, height: 119)
        let box = ConvergingBorder(focus: CGPoint(x: -50, y: 30)).path(in: rect).boundingRect
        XCTAssertGreaterThanOrEqual(box.minX, 0.5)
        XCTAssertLessThanOrEqual(box.maxX, 199.5)
        XCTAssertGreaterThanOrEqual(box.minY, 0.5)
        XCTAssertLessThanOrEqual(box.maxY, 118.5)
    }

    func testBorderOnEmptyRectIsEmpty() {
        XCTAssertTrue(ConvergingBorder(focus: .zero).path(in: .zero).isEmpty)
    }
}

// v3.0 composition planner: target boxes, single flux-free instruction, hysteresis, alignment.
import XCTest
import PearlCoachCore

final class CompositionV3Tests: XCTestCase {

    private func plan(kind: OpportunityKind, subjectBox: NormRect, mode: PhotographyMode,
                      aspect: Double = 0.75, horizon: Double? = nil, isDynamic: Bool = false,
                      config: CompositionPlannerConfig = CompositionPlannerConfig(),
                      frames: Int = 4) -> CompositionPlan {
        var planner = CompositionPlanner(config: config)
        let opp = sceneOpportunity(kind: kind, isDynamic: isDynamic)
        var out = CompositionPlan(opportunityID: opp.id, targetBox: NormRect(x: 0, y: 0, width: 0.1, height: 0.1))
        for i in 0..<frames {
            let subject = sceneSubject(box: subjectBox)
            out = planner.update(opportunity: opp, subject: subject, aspect: aspect, mode: mode,
                                 horizonDegrees: horizon, stability: 0.8, motionDelta: 0.01, frameIndex: i)
        }
        return out
    }

    func testTargetBoxesAreValidForEveryOpportunityKind() {
        for kind in OpportunityKind.allCases {
            let box = CompositionPlanner.targetBox(for: kind, mode: .automatic, aspect: 0.75)
            XCTAssertGreaterThan(box.width, 0, "\(kind) width")
            XCTAssertGreaterThan(box.height, 0, "\(kind) height")
            XCTAssertGreaterThanOrEqual(box.minX, 0, "\(kind) minX")
            XCTAssertGreaterThanOrEqual(box.minY, 0, "\(kind) minY")
            XCTAssertLessThanOrEqual(box.maxX, 1.0001, "\(kind) maxX")
            XCTAssertLessThanOrEqual(box.maxY, 1.0001, "\(kind) maxY")
            XCTAssertEqual(box.width, min(0.92, box.height / 0.75), accuracy: 0.02, "\(kind) aspect")
        }
    }

    func testDirectionalGuidanceRightAndUpIsSingleInstruction() {
        let target = sceneTarget(.architecture, .architecture)
        let subject = NormRect(x: target.x + 0.12, y: target.y + 0.12, width: target.width, height: target.height)
        let out = plan(kind: .architecture, subjectBox: subject, mode: .architecture)
        XCTAssertTrue(out.reliability >= 1 || out.horizontal != .none)
        XCTAssertEqual(out.horizontal, .right)
        XCTAssertEqual(out.vertical, .up)
        XCTAssertEqual(out.instruction, "Move phone right and up.")
        XCTAssertFalse(out.instruction.contains("left"))
        XCTAssertFalse(out.instruction.contains("down"))
        XCTAssertFalse(out.instruction.contains("Rotate"))
        XCTAssertFalse(out.isAligned)
    }

    func testDirectionalGuidanceLeftAndDown() {
        let target = sceneTarget(.architecture, .architecture)
        let subject = NormRect(x: target.x - 0.20, y: target.y - 0.20, width: target.width, height: target.height)
        let out = plan(kind: .architecture, subjectBox: subject, mode: .architecture)
        XCTAssertEqual(out.horizontal, .left)
        XCTAssertEqual(out.vertical, .down)
        XCTAssertEqual(out.instruction, "Move phone left and down.")
    }

    func testAlignedSubjectLocksCentered() {
        let target = sceneTarget(.architecture, .architecture)
        let out = plan(kind: .architecture, subjectBox: target, mode: .architecture)
        XCTAssertTrue(out.isAligned)
        XCTAssertEqual(out.horizontal, .none)
        XCTAssertNil(out.vertical)
        XCTAssertEqual(out.instruction, "Locked · Centered.")
        XCTAssertEqual(out.shortStatus, "Locked · Centered.")
        XCTAssertGreaterThanOrEqual(out.alignmentProgress, 0.9)
    }

    func testHorizonTiltProducesRotationHint() {
        let target = sceneTarget(.architecture, .architecture)
        let left = plan(kind: .architecture, subjectBox: target, mode: .architecture, horizon: 3.0)
        XCTAssertEqual(left.angle, .rotateLeft)
        XCTAssertEqual(left.instruction, "Rotate the phone left to level the frame.")
        XCTAssertFalse(left.isAligned)

        let right = plan(kind: .architecture, subjectBox: target, mode: .architecture, horizon: -3.0)
        XCTAssertEqual(right.angle, .rotateRight)
        XCTAssertEqual(right.instruction, "Rotate the phone right to level the frame.")
    }

    func testDistanceHintsCloserFartherAndFocalHints() {
        let arch = sceneTarget(.architecture, .architecture)
        // Subject box is half the target height/width → sizeRatio 0.5 → step closer.
        let closerBox = NormRect(x: arch.midX - arch.width * 0.25, y: arch.midY - arch.height * 0.25,
                                 width: arch.width * 0.5, height: arch.height * 0.5)
        let closer = plan(kind: .architecture, subjectBox: closerBox, mode: .architecture)
        XCTAssertEqual(closer.distance, .closer)
        XCTAssertEqual(closer.instruction, "Step closer.")

        // Much smaller than target → switch focal length instead of walking closer.
        let longerBox = NormRect(x: arch.midX - arch.width * 0.175, y: arch.midY - arch.height * 0.175,
                                 width: arch.width * 0.35, height: arch.height * 0.35)
        let longer = plan(kind: .architecture, subjectBox: longerBox, mode: .architecture)
        XCTAssertEqual(longer.focal, .longer)
        XCTAssertEqual(longer.instruction, "Zoom in slightly.")

        // Landscape (wide aspect 1.5): target is small enough to fit an oversized subject.
        let landTarget = sceneTarget(.landscape, .landscape, aspect: 1.5)
        let farBox = NormRect(x: landTarget.midX - 0.30, y: landTarget.midY - 0.45,
                              width: 0.60, height: 0.90)
        let farther = plan(kind: .landscape, subjectBox: farBox, mode: .landscape, aspect: 1.5)
        XCTAssertEqual(farther.distance, .farther)
        XCTAssertEqual(farther.instruction, "Step back.")

        let wideBox = NormRect(x: landTarget.midX - 0.3333, y: landTarget.midY - 0.50,
                               width: 0.6667, height: 0.98)
        let wider = plan(kind: .landscape, subjectBox: wideBox, mode: .landscape, aspect: 1.5, horizon: 3.0)
        XCTAssertEqual(wider.focal, .wider)
        XCTAssertEqual(wider.instruction, "Use a wider lens.")
        XCTAssertFalse(wider.instruction.contains("Rotate"))
    }

    func testHysteresisKeepsDirectionInsideShowHideBand() {
        let config = CompositionPlannerConfig(smoothing: 1.0)
        var planner = CompositionPlanner(config: config)
        let opp = sceneOpportunity(kind: .architecture)
        let target = sceneTarget(.architecture, .architecture)
        func box(offsetX: Double) -> NormRect {
            NormRect(x: target.x + offsetX, y: target.y, width: target.width, height: target.height)
        }
        func step(_ offsetX: Double, frame: Int) -> CompositionPlan {
            planner.update(opportunity: opp, subject: sceneSubject(box: box(offsetX: offsetX)),
                           aspect: 0.75, mode: .architecture, horizonDegrees: nil,
                           stability: 0.8, motionDelta: 0.01, frameIndex: frame)
        }

        _ = step(0.08, frame: 0) // unseen → still unreliable
        _ = step(0.08, frame: 1)
        let lockedIn = step(0.08, frame: 2)
        XCTAssertEqual(lockedIn.horizontal, .right)

        // Inside the hysteresis band (between hide 0.035 and show 0.065): keep the current arrow.
        let band = step(0.05, frame: 3)
        XCTAssertEqual(band.horizontal, .right)

        // Below hide threshold: release to none.
        let released = step(0.02, frame: 4)
        XCTAssertEqual(released.horizontal, .none)
    }
}

// Real-time guidance: arrows only when tracking is reliable, hysteresis, closer flag, release.
import XCTest
import PearlCoachCore

final class GuideTrackerTests: XCTestCase {

    private let target = NormRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5) // mid (0.5, 0.5)

    func testArrowsOnlyAfterStableTracking() {
        var tracker = GuideTracker()
        let subject = NormRect(x: 0.70, y: 0.25, width: 0.2, height: 0.4) // midX 0.80 → dx +0.30

        var out = tracker.update(subject: subject, target: target, stableFrames: 1,
                                 motionDelta: 0.01, subjectConfidence: 0.8)
        XCTAssertFalse(out.reliable)
        XCTAssertEqual(out.guide, .none)
        XCTAssertEqual(out.confidence, 0, accuracy: 1e-9)

        out = tracker.update(subject: subject, target: target, stableFrames: 2,
                             motionDelta: 0.01, subjectConfidence: 0.8)
        XCTAssertFalse(out.reliable)
        XCTAssertEqual(out.guide, .none)

        out = tracker.update(subject: subject, target: target, stableFrames: 3,
                             motionDelta: 0.01, subjectConfidence: 0.8)
        XCTAssertTrue(out.reliable)
        XCTAssertEqual(out.guide, .right)
        XCTAssertGreaterThan(out.offsetX, 0.2)
        XCTAssertFalse(out.closer)
        XCTAssertGreaterThan(out.confidence, 0)
        XCTAssertEqual(out.targetBox, target)
    }

    func testArrowsSuppressedWhenCameraMoves() {
        var tracker = GuideTracker()
        let subject = NormRect(x: 0.70, y: 0.25, width: 0.2, height: 0.4)
        var out = GuideOutput.empty(target: target)
        for _ in 0..<5 {
            out = tracker.update(subject: subject, target: target, stableFrames: 6,
                                 motionDelta: 0.09, subjectConfidence: 0.8)
        }
        XCTAssertFalse(out.reliable)
        XCTAssertEqual(out.guide, .none)
        XCTAssertNil(out.vertical)
        XCTAssertFalse(out.closer)
    }

    func testArrowsSuppressedWhenConfidenceLow() {
        var tracker = GuideTracker()
        let subject = NormRect(x: 0.70, y: 0.25, width: 0.2, height: 0.4)
        var out = GuideOutput.empty(target: target)
        for _ in 0..<5 {
            out = tracker.update(subject: subject, target: target, stableFrames: 6,
                                 motionDelta: 0.01, subjectConfidence: 0.2)
        }
        XCTAssertFalse(out.reliable)
        XCTAssertEqual(out.guide, .none)
    }

    func testArrowsSuppressedUntilSubjectStableFramesReached() {
        var tracker = GuideTracker()
        let subject = NormRect(x: 0.70, y: 0.25, width: 0.2, height: 0.4)
        var out = GuideOutput.empty(target: target)
        for _ in 0..<6 {
            out = tracker.update(subject: subject, target: target, stableFrames: 2,
                                 motionDelta: 0.01, subjectConfidence: 0.8)
        }
        XCTAssertFalse(out.reliable)
        XCTAssertEqual(out.guide, .none)
    }

    func testHysteresisPreventsFlicker() {
        var tracker = GuideTracker()
        let far = NormRect(x: 0.70, y: 0.25, width: 0.2, height: 0.4)     // dx +0.30
        let near = NormRect(x: 0.50, y: 0.25, width: 0.2, height: 0.4)    // dx +0.10, inside hysteresis band
        let inside = NormRect(x: 0.42, y: 0.25, width: 0.2, height: 0.4)  // dx +0.02, inside dead zone

        for _ in 0..<3 {
            _ = tracker.update(subject: far, target: target, stableFrames: 5,
                               motionDelta: 0.01, subjectConfidence: 0.8)
        }
        // Smoothed offset is still large → arrow stays visible.
        var out = tracker.update(subject: near, target: target, stableFrames: 5,
                                 motionDelta: 0.01, subjectConfidence: 0.8)
        XCTAssertEqual(out.guide, .right)
        XCTAssertTrue(out.reliable)

        // Once smoothed into the dead zone the arrow clears.
        for _ in 0..<10 {
            out = tracker.update(subject: inside, target: target, stableFrames: 5,
                                 motionDelta: 0.01, subjectConfidence: 0.8)
        }
        XCTAssertEqual(out.guide, .none)
        XCTAssertTrue(out.reliable)
    }

    func testVerticalGuideReportedAlongsideHorizontal() {
        var tracker = GuideTracker()
        let subject = NormRect(x: 0.70, y: 0.72, width: 0.2, height: 0.2) // mid (0.80, 0.82)
        var out = GuideOutput.empty(target: target)
        for _ in 0..<4 {
            out = tracker.update(subject: subject, target: target, stableFrames: 5,
                                 motionDelta: 0.01, subjectConfidence: 0.8)
        }
        XCTAssertTrue(out.reliable)
        XCTAssertEqual(out.guide, .right)
        XCTAssertEqual(out.vertical, .up)
        XCTAssertTrue(out.closer) // 0.2/0.5 = 0.4 < 0.55
    }

    func testCloserFlagWhenSubjectTooSmall() {
        var tracker = GuideTracker()
        let subject = NormRect(x: 0.45, y: 0.45, width: 0.1, height: 0.1)
        var out = GuideOutput.empty(target: target)
        for _ in 0..<4 {
            out = tracker.update(subject: subject, target: target, stableFrames: 5,
                                 motionDelta: 0.01, subjectConfidence: 0.8)
        }
        XCTAssertTrue(out.reliable)
        XCTAssertTrue(out.closer)
        XCTAssertEqual(out.guide, .none)
        XCTAssertNil(out.vertical)
    }

    func testSubjectLostReleasesSmoothingAndArrows() {
        var tracker = GuideTracker()
        let subject = NormRect(x: 0.70, y: 0.25, width: 0.2, height: 0.4)
        for _ in 0..<4 {
            _ = tracker.update(subject: subject, target: target, stableFrames: 5,
                               motionDelta: 0.01, subjectConfidence: 0.8)
        }
        var out = GuideOutput.empty(target: target)
        for _ in 0..<3 {
            out = tracker.update(subject: nil, target: target, stableFrames: 0,
                                 motionDelta: 0.01, subjectConfidence: 0)
            XCTAssertNotNil(out.smoothedSubject) // still held within releaseFrames
        }
        XCTAssertFalse(out.reliable)
        XCTAssertEqual(out.guide, .none)
        for _ in 0..<3 {
            out = tracker.update(subject: nil, target: target, stableFrames: 0,
                                 motionDelta: 0.01, subjectConfidence: 0)
        }
        XCTAssertNil(out.smoothedSubject)
    }

    func testResetClearsState() {
        var tracker = GuideTracker()
        let subject = NormRect(x: 0.70, y: 0.25, width: 0.2, height: 0.4)
        for _ in 0..<4 {
            _ = tracker.update(subject: subject, target: target, stableFrames: 5,
                               motionDelta: 0.01, subjectConfidence: 0.8)
        }
        tracker.reset()
        let out = tracker.update(subject: subject, target: target, stableFrames: 1,
                                 motionDelta: 0.01, subjectConfidence: 0.8)
        XCTAssertFalse(out.reliable)
        XCTAssertEqual(out.guide, .none)
    }

    func testFramingTargetFitsInsideFrameForEveryModeAndOrientation() {
        for mode in PhotographyMode.allCases {
            for aspect in [0.5, 0.75, 1.0, 1.33, 1.78] {
                let box = FramingTarget.targetBox(mode: mode, aspect: aspect)
                XCTAssertGreaterThan(box.width, 0.1, "\(mode.rawValue) aspect \(aspect)")
                XCTAssertGreaterThan(box.height, 0.1)
                XCTAssertGreaterThanOrEqual(box.minX, 0)
                XCTAssertGreaterThanOrEqual(box.minY, 0)
                XCTAssertLessThanOrEqual(box.maxX, 1.0001)
                XCTAssertLessThanOrEqual(box.maxY, 1.0001)
                XCTAssertEqual(box.midX, 0.5, accuracy: 0.02, "\(mode.rawValue)")
                XCTAssertEqual(box.midY, 0.5, accuracy: 0.02, "\(mode.rawValue)")
            }
        }
    }
}

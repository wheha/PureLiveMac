import XCTest
@testable import PureLiveMac

final class LiveSyncControllerTests: XCTestCase {
    func testPrimingBufferTrimsOlderGOPAndStartsAtLatestKeyframe() {
        let config = LiveSyncController.Config.forProfile(.ultraLow)
        var priming = LivePrimingBuffer<String>()

        // Older GOP: keyframe at 0ms + frames up to 500ms
        priming.append(packet: "a_old", ptsMs: -100, isVideo: false, isKeyframe: false, now: 0.00, config: config)
        priming.append(packet: "v_kf0", ptsMs: 0, isVideo: true, isKeyframe: true, now: 0.01, config: config)
        priming.append(packet: "v_p1", ptsMs: 300, isVideo: true, isKeyframe: false, now: 0.02, config: config)

        // Newer GOP: keyframe at 1000ms + frames to 1250ms
        priming.append(packet: "a_keep", ptsMs: 990, isVideo: false, isKeyframe: false, now: 0.03, config: config)
        priming.append(packet: "v_kf1", ptsMs: 1_000, isVideo: true, isKeyframe: true, now: 0.04, config: config)
        priming.append(packet: "v_p2", ptsMs: 1_250, isVideo: true, isKeyframe: false, now: 0.05, config: config)

        XCTAssertTrue(priming.shouldRelease(now: 0.12, config: config))
        let drained = priming.drain()
        XCTAssertEqual(drained.startPTSMs, 1_000)
        XCTAssertFalse(drained.entries.contains(where: { $0.packet == "v_kf0" || $0.packet == "v_p1" || $0.packet == "a_old" }))
        XCTAssertTrue(drained.entries.contains(where: { $0.packet == "v_kf1" }))
        XCTAssertTrue(drained.entries.contains(where: { $0.packet == "a_keep" }))
    }

    func testSteadyStateDeadbandHysteresisAndCatchup() {
        var controller = LiveSyncController(profile: .ultraLow)
        controller.reset(now: 1.0)

        // Inside deadband: stays locked at 1.00x.
        XCTAssertEqual(controller.evaluate(bufferedSeconds: 0.42, now: 2.0), .keep)
        XCTAssertEqual(controller.evaluate(bufferedSeconds: 0.62, now: 2.5), .keep)
        XCTAssertEqual(controller.currentRate, 1.0)

        // Mild lag triggers 1.05x catch-up.
        XCTAssertEqual(controller.evaluate(bufferedSeconds: 0.85, now: 3.0), .setRate(1.05))
        XCTAssertTrue(controller.isCatchingUp)

        // Stays in catch-up until drained close to effectiveTarget + 0.05 (0.45s).
        XCTAssertEqual(controller.evaluate(bufferedSeconds: 0.55, now: 4.0), .keep)
        XCTAssertEqual(controller.evaluate(bufferedSeconds: 0.44, now: 5.0), .setRate(1.0))
        XCTAssertFalse(controller.isCatchingUp)

        // Fast lag triggers 1.12x catch-up.
        XCTAssertEqual(controller.evaluate(bufferedSeconds: 1.60, now: 6.0), .setRate(1.12))

        // Severe lag requests keyframe live jump.
        XCTAssertEqual(controller.evaluate(bufferedSeconds: 3.20, now: 7.0), .requestKeyframeJump)
        controller.acknowledgeJump(now: 7.1)
        XCTAssertEqual(controller.currentRate, 1.0)
        XCTAssertFalse(controller.isCatchingUp)
    }

    func testUnderrunAdaptsTargetUpwardAndDecaysAfterStability() {
        var controller = LiveSyncController(profile: .ultraLow)
        controller.reset(now: 0.0)
        let initialTarget = controller.effectiveTarget

        // Sustained low buffer (> 0.12s) triggers rebuffering pause & target bump.
        XCTAssertEqual(controller.evaluate(bufferedSeconds: 0.02, now: 1.00), .keep)
        XCTAssertEqual(controller.evaluate(bufferedSeconds: 0.01, now: 1.20), .rebufferingPause)
        XCTAssertTrue(controller.isRebuffering)
        XCTAssertGreaterThan(controller.effectiveTarget, initialTarget)

        // Recovers once buffer reaches resume threshold.
        XCTAssertEqual(controller.evaluate(bufferedSeconds: 0.45, now: 2.00), .setRate(1.0))
        XCTAssertFalse(controller.isRebuffering)
        let bumped = controller.effectiveTarget

        // Decays back toward baseTarget after 30s of clean playback.
        _ = controller.evaluate(bufferedSeconds: 0.50, now: 33.00)
        XCTAssertLessThan(controller.effectiveTarget, bumped)
    }

    func testSiteHelpersForMCDNAndDouyuLeaseParsing() {
        XCTAssertTrue(BilibiliSite.isMCDN("https://cn-gd-mcdn-01.bilivideo.com/live-bvc/test.flv"))
        XCTAssertFalse(BilibiliSite.isMCDN("https://d1--cn-gotcha04.bilivideo.com/live-bvc/test.flv"))

        let patched = DouyuSite.patchDouyuExpiry("https://hdltct.douyucdn.cn/live/1.flv?expire=300&fcdn=ws")
        XCTAssertTrue(patched.hasSuffix("&expire=0"))
        XCTAssertEqual(DouyuSite.leaseDuration(for: patched), 255)
        XCTAssertNil(DouyuSite.leaseDuration(for: "https://hdltct.douyucdn.cn/live/1.flv?wsAuth=abc"))
    }
}

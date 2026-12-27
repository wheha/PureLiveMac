import XCTest
@testable import PureLiveMac

final class LiveSyncControllerTests: XCTestCase {
    func testPrimingBufferTrimsOlderGOPAndResetsLatestVideoDTS() {
        let config = LiveSyncController.Config.forProfile(.ultraLow)
        var priming = LivePrimingBuffer<String>()

        // Older GOP: keyframe at 0ms + frames up to 500ms
        priming.append(packet: "a_old", dtsMs: -100, ptsMs: -100, isVideo: false, isKeyframe: false, now: 0.00, config: config)
        priming.append(packet: "v_kf0", dtsMs: 0, ptsMs: 0, isVideo: true, isKeyframe: true, now: 0.01, config: config)
        priming.append(packet: "v_p1", dtsMs: 500, ptsMs: 500, isVideo: true, isKeyframe: false, now: 0.02, config: config)

        // Newer GOP: keyframe at 1000ms resets the latest anchor span to 0 until more frames arrive.
        priming.append(packet: "a_keep", dtsMs: 990, ptsMs: 990, isVideo: false, isKeyframe: false, now: 0.03, config: config)
        priming.append(packet: "v_kf1", dtsMs: 1_000, ptsMs: 1_000, isVideo: true, isKeyframe: true, now: 0.04, config: config)
        XCTAssertEqual(priming.bufferedVideoSeconds, 0, accuracy: 0.001)

        priming.append(packet: "v_p2", dtsMs: 1_520, ptsMs: 1_520, isVideo: true, isKeyframe: false, now: 0.25, config: config)
        XCTAssertEqual(priming.bufferedVideoSeconds, 0.52, accuracy: 0.001)
        XCTAssertTrue(priming.shouldRelease(now: 0.25, config: config))

        let drained = priming.drain(config: config)
        XCTAssertEqual(drained.startPTSMs, 1_000)
        XCTAssertEqual(drained.startDTSMs, 1_000)
        XCTAssertFalse(drained.entries.contains(where: { $0.packet == "v_kf0" || $0.packet == "v_p1" || $0.packet == "a_old" }))
        XCTAssertTrue(drained.entries.contains(where: { $0.packet == "v_kf1" }))
        XCTAssertTrue(drained.entries.contains(where: { $0.packet == "a_keep" }))
    }

    func testPrimingDoesNotPrematurelyReleaseOnDeepBFrameCTS() {
        let config = LiveSyncController.Config.forProfile(.ultraLow)
        var priming = LivePrimingBuffer<String>()

        // Mirrors real bili:1887756092 stream with 633ms B-frame pyramid CTS.
        priming.append(packet: "v_kf", dtsMs: 2_036, ptsMs: 2_169, isVideo: true, isKeyframe: true, now: 0.00, config: config)
        priming.append(packet: "v_p1", dtsMs: 2_069, ptsMs: 2_702, isVideo: true, isKeyframe: false, now: 0.02, config: config)
        XCTAssertEqual(priming.bufferedVideoSeconds, 0.0, accuracy: 0.001)
        XCTAssertFalse(priming.shouldRelease(now: 0.25, config: config))

        // Real DTS still short of requiredStartSeconds (~1.033s).
        priming.append(packet: "v_p2", dtsMs: 2_600, ptsMs: 2_700, isVideo: true, isKeyframe: false, now: 0.30, config: config)
        XCTAssertFalse(priming.shouldRelease(now: 0.35, config: config))

        // Once real DTS frontier clears anchor PTS + requiredStartSeconds, priming releases safely.
        priming.append(packet: "v_p3", dtsMs: 3_210, ptsMs: 3_340, isVideo: true, isKeyframe: false, now: 0.45, config: config)
        XCTAssertGreaterThanOrEqual(priming.bufferedVideoSeconds, priming.requiredStartSeconds(config: config))
        XCTAssertTrue(priming.shouldRelease(now: 0.45, config: config))
    }

    func testPrimingKeepsPreviousGOPWhenLatestKeyframeHasTinyTail() {
        let config = LiveSyncController.Config.forProfile(.ultraLow)
        var priming = LivePrimingBuffer<String>()

        priming.append(packet: "v_kf0", dtsMs: 0, ptsMs: 0, isVideo: true, isKeyframe: true, now: 0.00, config: config)
        priming.append(packet: "v_p1", dtsMs: 1_800, ptsMs: 1_800, isVideo: true, isKeyframe: false, now: 0.10, config: config)
        priming.append(packet: "v_kf1", dtsMs: 2_000, ptsMs: 2_000, isVideo: true, isKeyframe: true, now: 0.85, config: config)
        priming.append(packet: "v_p2", dtsMs: 2_050, ptsMs: 2_050, isVideo: true, isKeyframe: false, now: 0.88, config: config)

        let drained = priming.drain(config: config)
        XCTAssertEqual(drained.startDTSMs, 0)
        XCTAssertEqual(drained.startPTSMs, 0)
        XCTAssertTrue(drained.entries.contains(where: { $0.packet == "v_kf0" }))
    }

    func testSteadyStateNeverChangesRateAndTriggersPreBufferedSnapOnlyAboveThreshold() {
        var controller = LiveSyncController(profile: .ultraLow)
        controller.reset(now: 1.0)

        // Default GOP=2.0s + target=0.55s + 0.80s margin => snapLimit = 3.35s.
        XCTAssertEqual(controller.evaluate(bufferedSeconds: 0.55, now: 2.0), .keep)
        XCTAssertEqual(controller.evaluate(bufferedSeconds: 1.20, now: 2.5), .keep)
        XCTAssertEqual(controller.evaluate(bufferedSeconds: 2.90, now: 3.0), .keep)

        // Exceeding snapLimit (3.35s) triggers atomic pre-buffered live snap.
        XCTAssertEqual(controller.evaluate(bufferedSeconds: 3.45, now: 4.0), .beginLiveSnap)
        XCTAssertTrue(controller.isSnapping)

        // Does not re-trigger while snap is pending.
        XCTAssertEqual(controller.evaluate(bufferedSeconds: 3.60, now: 4.2), .keep)
        controller.acknowledgeSnap(now: 4.5)
        XCTAssertFalse(controller.isSnapping)

        // Cooldown prevents rapid repeated snaps within 15 seconds.
        XCTAssertEqual(controller.evaluate(bufferedSeconds: 3.60, now: 18.0), .keep)
        XCTAssertEqual(controller.evaluate(bufferedSeconds: 3.60, now: 20.0), .beginLiveSnap)
    }

    func testUnderrunAdaptsTargetUpwardResumesAndDecaysAfterStability() {
        var controller = LiveSyncController(profile: .ultraLow)
        controller.reset(now: 0.0)
        XCTAssertEqual(controller.effectiveTarget, 0.55, accuracy: 0.001)

        // Momentary 0.20s low-buffer dip must NOT trigger a hard rebuffer freeze.
        XCTAssertEqual(controller.evaluate(bufferedSeconds: 0.02, now: 1.00), .keep)
        XCTAssertEqual(controller.evaluate(bufferedSeconds: 0.01, now: 1.20), .keep)

        // Sustained low buffer (>= 0.30s) triggers rebuffering pause & bumps effectiveTarget from 0.55s to 0.75s.
        XCTAssertEqual(controller.evaluate(bufferedSeconds: 0.01, now: 1.35), .rebufferingPause)
        XCTAssertTrue(controller.isRebuffering)
        XCTAssertEqual(controller.effectiveTarget, 0.75, accuracy: 0.001)

        // Regression check: must NOT prematurely resume at the old 0.55s target!
        XCTAssertEqual(controller.evaluate(bufferedSeconds: 0.60, now: 2.00), .keep)
        XCTAssertTrue(controller.isRebuffering)

        // Resumes once buffer reaches the adapted effectiveTarget (0.75s).
        XCTAssertEqual(controller.evaluate(bufferedSeconds: 0.76, now: 2.20), .resume)
        XCTAssertFalse(controller.isRebuffering)
        let bumped = controller.effectiveTarget

        // Decays back toward requiredFloor after 30s of clean playback.
        _ = controller.evaluate(bufferedSeconds: 0.80, now: 33.00)
        XCTAssertLessThan(controller.effectiveTarget, bumped)
    }

    func testPreChunkTroughAndBurstGapAdaptationPreventsRepeatedFreezes() {
        var controller = LiveSyncController(profile: .ultraLow)
        controller.reset(now: 0.0)

        // Mirrors douyu:100 stream characteristics: 334ms CTS + 550ms steady burst gaps.
        controller.recordStreamMetrics(maxCTSSec: 0.334, burstGapSec: 0.55, now: 1.0)
        let floor = controller.requiredFloor
        XCTAssertGreaterThan(floor, 0.90)

        XCTAssertEqual(controller.recordPreChunkTrough(safeBufferedSeconds: -0.05, now: 1.5), .rebufferingPause)
        XCTAssertTrue(controller.isRebuffering)
        XCTAssertGreaterThanOrEqual(controller.effectiveTarget, floor)

        // Must wait until adapted effectiveTarget before resuming.
        XCTAssertEqual(controller.evaluate(bufferedSeconds: 0.70, now: 2.0), .keep)
        XCTAssertEqual(controller.evaluate(bufferedSeconds: controller.effectiveTarget + 0.05, now: 2.5), .resume)

        // Clean-playback decay over 60s+ must never drop below requiredFloor.
        _ = controller.evaluate(bufferedSeconds: controller.effectiveTarget + 0.1, now: 35.0)
        _ = controller.evaluate(bufferedSeconds: controller.effectiveTarget + 0.1, now: 66.0)
        _ = controller.evaluate(bufferedSeconds: controller.effectiveTarget + 0.1, now: 97.0)
        XCTAssertGreaterThanOrEqual(controller.effectiveTarget, floor - 0.001)
    }

    func testDynamicSnapLimitRespectsLongFourSecondGOP() {
        var controller = LiveSyncController(profile: .ultraLow)
        controller.reset(now: 0.0)
        controller.recordStreamMetrics(gopSeconds: 4.17, now: 4.2)

        XCTAssertGreaterThan(controller.snapLimit, 4.8)
        XCTAssertEqual(controller.evaluate(bufferedSeconds: 4.50, now: 5.0), .keep)
    }

    func testDouyuPrioritizeCDNsDeprioritizesSCDN() {
        let input: [(code: String, name: String)] = [
            ("scdn-ali", "SCDN阿里"),
            ("ws-h5", "网宿"),
            ("scdn-tx", "SCDN腾讯"),
            ("tct-h5", "腾讯"),
        ]
        let ordered = DouyuSite.prioritizeCDNs(input)
        XCTAssertEqual(ordered.map(\.code), ["ws-h5", "tct-h5", "scdn-ali", "scdn-tx"])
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

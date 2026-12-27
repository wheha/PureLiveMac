import XCTest
@testable import PureLiveMac

final class LiveSyncControllerTests: XCTestCase {
    func testPrimingBufferTrimsOlderGOPAndResetsLatestVideoPTS() {
        let config = LiveSyncController.Config.forProfile(.ultraLow)
        var priming = LivePrimingBuffer<String>()

        // Older GOP: keyframe at 0ms + frames up to 500ms (>= primingMinMediaSeconds 0.38s)
        priming.append(packet: "a_old", ptsMs: -100, isVideo: false, isKeyframe: false, now: 0.00, config: config)
        priming.append(packet: "v_kf0", ptsMs: 0, isVideo: true, isKeyframe: true, now: 0.01, config: config)
        priming.append(packet: "v_p1", ptsMs: 500, isVideo: true, isKeyframe: false, now: 0.02, config: config)

        // Newer GOP: keyframe at 1000ms (resets latestVideoPTSMs to 1000 -> span is 0.0 until frames arrive!)
        priming.append(packet: "a_keep", ptsMs: 990, isVideo: false, isKeyframe: false, now: 0.03, config: config)
        priming.append(packet: "v_kf1", ptsMs: 1_000, isVideo: true, isKeyframe: true, now: 0.04, config: config)
        XCTAssertEqual(priming.bufferedVideoSeconds, 0, accuracy: 0.001)

        priming.append(packet: "v_p2", ptsMs: 1_400, isVideo: true, isKeyframe: false, now: 0.25, config: config)
        XCTAssertEqual(priming.bufferedVideoSeconds, 0.40, accuracy: 0.001)
        XCTAssertTrue(priming.shouldRelease(now: 0.25, config: config))

        let drained = priming.drain()
        XCTAssertEqual(drained.startPTSMs, 1_000)
        XCTAssertFalse(drained.entries.contains(where: { $0.packet == "v_kf0" || $0.packet == "v_p1" || $0.packet == "a_old" }))
        XCTAssertTrue(drained.entries.contains(where: { $0.packet == "v_kf1" }))
        XCTAssertTrue(drained.entries.contains(where: { $0.packet == "a_keep" }))
    }

    func testSteadyStateNeverChangesRateAndTriggersPreBufferedSnapOnlyAboveThreshold() {
        var controller = LiveSyncController(profile: .ultraLow)
        controller.reset(now: 1.0)

        // Normal 2.0s GOP burst stays .keep (locked 1.00x, never false-snaps).
        XCTAssertEqual(controller.evaluate(bufferedSeconds: 0.50, now: 2.0), .keep)
        XCTAssertEqual(controller.evaluate(bufferedSeconds: 1.20, now: 2.5), .keep)
        XCTAssertEqual(controller.evaluate(bufferedSeconds: 2.10, now: 3.0), .keep)

        // Exceeding snapThreshold (2.60s) triggers atomic pre-buffered live snap.
        XCTAssertEqual(controller.evaluate(bufferedSeconds: 2.70, now: 4.0), .beginLiveSnap)
        XCTAssertTrue(controller.isSnapping)

        // Does not re-trigger while snap is pending.
        XCTAssertEqual(controller.evaluate(bufferedSeconds: 3.10, now: 4.2), .keep)
        controller.acknowledgeSnap(now: 4.5)
        XCTAssertFalse(controller.isSnapping)

        // Cooldown prevents rapid repeated snaps within 10 seconds.
        XCTAssertEqual(controller.evaluate(bufferedSeconds: 2.90, now: 12.0), .keep)
        XCTAssertEqual(controller.evaluate(bufferedSeconds: 2.90, now: 15.0), .beginLiveSnap)
    }

    func testUnderrunAdaptsTargetUpwardResumesAndDecaysAfterStability() {
        var controller = LiveSyncController(profile: .ultraLow)
        controller.reset(now: 0.0)
        XCTAssertEqual(controller.effectiveTarget, 0.50, accuracy: 0.001)

        // Momentary 0.20s low-buffer dip must NOT trigger a hard rebuffer freeze.
        XCTAssertEqual(controller.evaluate(bufferedSeconds: 0.02, now: 1.00), .keep)
        XCTAssertEqual(controller.evaluate(bufferedSeconds: 0.01, now: 1.20), .keep)

        // Sustained low buffer (>= 0.35s) triggers rebuffering pause & bumps effectiveTarget from 0.50s to 0.70s.
        XCTAssertEqual(controller.evaluate(bufferedSeconds: 0.01, now: 1.40), .rebufferingPause)
        XCTAssertTrue(controller.isRebuffering)
        XCTAssertEqual(controller.effectiveTarget, 0.70, accuracy: 0.001)

        // Regression check: must NOT prematurely resume at the old 0.50s target!
        XCTAssertEqual(controller.evaluate(bufferedSeconds: 0.55, now: 2.00), .keep)
        XCTAssertTrue(controller.isRebuffering)

        // Resumes once buffer reaches the adapted effectiveTarget (0.70s).
        XCTAssertEqual(controller.evaluate(bufferedSeconds: 0.72, now: 2.20), .resume)
        XCTAssertFalse(controller.isRebuffering)
        let bumped = controller.effectiveTarget

        // Decays back toward targetBuffer after 30s of clean playback.
        _ = controller.evaluate(bufferedSeconds: 0.80, now: 33.00)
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

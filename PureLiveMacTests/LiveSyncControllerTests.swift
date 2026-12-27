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

    func testBilibiliAccessIdExtractionAndWBIEncoding() {
        let plainHTML = #"window.__data = {"access_id":"eyJ.a+b/c="};"#
        XCTAssertEqual(BilibiliSite.extractAccessId(from: plainHTML), "eyJ.a+b/c=")

        let escapedHTML = #"{\"access_id\":\"eyJ.a\/b=\"}"#
        XCTAssertEqual(BilibiliSite.extractAccessId(from: escapedHTML), "eyJ.a/b=")

        XCTAssertNil(BilibiliSite.extractAccessId(from: "<html><body>no id</body></html>"))
        XCTAssertEqual(BilibiliSite.wbiEncode("a+b/c=d!e'f(g)h*i"), "a%2Bb%2Fc%3Ddefghi")
    }

    func testBilibiliAreaRoomsFiltersNonLiveStatus() {
        let list: [[String: Any]] = [
            ["roomid": 101, "title": "live1", "uname": "u1", "cover": "https://i0.hdslb.com/a.jpg", "face": "", "online": 10, "area_name": "LOL", "live_status": 1],
            ["roomid": 102, "title": "omitted", "uname": "u2", "cover": "https://i0.hdslb.com/b.jpg@400w.jpg", "face": "", "online": 20, "area_name": "LOL"],
            ["roomid": 103, "title": "offline", "uname": "u3", "cover": "https://i0.hdslb.com/c.jpg", "face": "", "online": 30, "area_name": "LOL", "live_status": 0],
            ["roomid": 104, "title": "carousel", "uname": "u4", "cover": "https://i0.hdslb.com/d.jpg", "face": "", "online": 40, "area_name": "LOL", "live_status": 2],
            ["roomid": "", "title": "empty", "uname": "u5", "cover": "", "face": "", "online": 5, "area_name": "LOL", "live_status": 1],
        ]
        let rooms = BilibiliSite.parseAreaRooms(from: list, appendThumbSuffix: true)
        XCTAssertEqual(rooms.map(\.roomId), ["101", "102"])
        XCTAssertEqual(rooms[0].cover, "https://i0.hdslb.com/a.jpg@400w.jpg")
        XCTAssertEqual(rooms[1].cover, "https://i0.hdslb.com/b.jpg@400w.jpg")
    }

    func testDouyuBrowseRoomsFiltersVideoLoopAndReplayMarkers() {
        let list: [[String: Any]] = [
            ["type": 1, "rid": 1, "rn": "allpage-live-0", "nn": "a", "rsst": 0, "rst": 0],
            ["type": 1, "rid": 2, "rn": "allpage-live-3006", "nn": "b", "rsst": 3006, "rst": 3],
            ["type": 1, "rid": 3, "rn": "allpage-replay-3005", "nn": "c", "rsst": 3005, "rst": 3],
            ["type": 1, "rid": 4, "rn": "mixlist-replay-rst3", "nn": "d", "rst": 3],
            ["type": 1, "rid": 5, "rn": "explicit-videoloop", "nn": "e", "videoLoop": 1, "rsst": 0, "rst": 0],
            ["type": 1, "rid": 6, "rn": "explicit-offline", "nn": "f", "show_status": 2, "rsst": 0, "rst": 0],
            ["type": 2, "rid": 7, "rn": "non-room", "nn": "g", "rsst": 0, "rst": 0],
        ]
        let rooms = DouyuSite.parseBrowseRooms(from: list)
        XCTAssertEqual(rooms.map(\.roomId), ["1", "2"])
    }

    func testHuyaBrowseRoomsFiltersReplayAndOfflineItems() {
        let list: [[String: Any]] = [
            ["profileRoom": "10", "introduction": "live", "nick": "a", "screenshot": "https://img.huya.com/1.jpg", "totalCount": "100", "gameFullName": "LOL"],
            ["profileRoom": "11", "introduction": "replay-bool", "nick": "b", "isReplay": true, "screenshot": "", "totalCount": "50", "gameFullName": "LOL"],
            ["profileRoom": "12", "introduction": "offline", "nick": "c", "gameLiveOn": 0, "screenshot": "", "totalCount": "50", "gameFullName": "LOL"],
            ["profileRoom": "13", "introduction": "tag-replay", "nick": "d", "recommendTagName": "重播", "screenshot": "", "totalCount": "50", "gameFullName": "LOL"],
        ]
        let rooms = HuyaSite.parseBrowseRooms(from: list)
        XCTAssertEqual(rooms.map(\.roomId), ["10"])
        XCTAssertEqual(rooms[0].cover, "https://img.huya.com/1.jpg?x-oss-process=style/w338_h190&")
    }

    func testCarouselStatusIsNotLive() {
        let carousel = LiveRoom(platform: .bilibili, roomId: "1", title: "轮播", nick: "u", cover: "", avatar: "", watching: "0", area: "", status: .carousel)
        let live = LiveRoom(platform: .bilibili, roomId: "2", title: "直播", nick: "u", cover: "", avatar: "", watching: "1", area: "", status: .live)
        XCTAssertFalse(carousel.isLive)
        XCTAssertTrue(live.isLive)
    }

    func testBilibiliAreaRoomsFallsBackToUserCoverSystemCoverAndRoomId() {
        let list: [[String: Any]] = [
            ["room_id": 201, "title": "t1", "uname": "u1", "cover": "", "user_cover": "https://i0.hdslb.com/user.jpg", "system_cover": "https://i0.hdslb.com/sys.jpg", "online": 10, "area_name": "单机游戏"],
            ["roomid": 202, "title": "t2", "uname": "u2", "cover": "", "user_cover": "", "system_cover": "https://i0.hdslb.com/sys2.jpg?x=1", "online": 20, "area_name": "单机游戏"],
        ]
        let rooms = BilibiliSite.parseAreaRooms(from: list, appendThumbSuffix: true)
        XCTAssertEqual(rooms.map(\.roomId), ["201", "202"])
        XCTAssertEqual(rooms[0].cover, "https://i0.hdslb.com/user.jpg@400w.jpg")
        XCTAssertEqual(rooms[1].cover, "https://i0.hdslb.com/sys2.jpg?x=1")
    }

    func testLiveRoomMergedPreservesCachedMetadataWhenOffline() {
        let cached = LiveRoom(
            platform: .douyin,
            roomId: "12345",
            title: "缓存标题",
            nick: "缓存主播",
            cover: "https://img.example.com/cover.jpg",
            avatar: "https://img.example.com/avatar.jpg",
            watching: "8888",
            area: "英雄联盟",
            status: .live
        )
        let offlineSparse = LiveRoom(
            platform: .douyin,
            roomId: "12345",
            title: "12345",
            nick: "",
            cover: "",
            avatar: "",
            watching: "123",
            area: "",
            status: .offline
        )
        let mergedOffline = cached.merged(with: offlineSparse)
        XCTAssertEqual(mergedOffline.status, .offline)
        XCTAssertEqual(mergedOffline.title, "缓存标题")
        XCTAssertEqual(mergedOffline.nick, "缓存主播")
        XCTAssertEqual(mergedOffline.cover, "https://img.example.com/cover.jpg")
        XCTAssertEqual(mergedOffline.avatar, "https://img.example.com/avatar.jpg")
        XCTAssertEqual(mergedOffline.area, "英雄联盟")
        XCTAssertEqual(mergedOffline.watching, "")

        let liveUpdate = LiveRoom(
            platform: .douyin,
            roomId: "12345",
            title: "新标题",
            nick: "",
            cover: "https://img.example.com/new.jpg",
            avatar: "",
            watching: "9999",
            area: "单机游戏",
            status: .live
        )
        let mergedLive = mergedOffline.merged(with: liveUpdate)
        XCTAssertEqual(mergedLive.status, .live)
        XCTAssertEqual(mergedLive.title, "新标题")
        XCTAssertEqual(mergedLive.nick, "缓存主播")
        XCTAssertEqual(mergedLive.cover, "https://img.example.com/new.jpg")
        XCTAssertEqual(mergedLive.area, "单机游戏")
        XCTAssertEqual(mergedLive.watching, "9999")
    }

    @MainActor
    func testLibraryStoreAppliesRefreshedDetailsAndSortsFavoritesOnly() {
        let suiteName = "purelive.test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = LibraryStore(defaults: defaults)
        let roomA = LiveRoom(platform: .bilibili, roomId: "1", title: "A", nick: "nA", cover: "cA", avatar: "aA", watching: "100", area: "游戏", status: .live)
        let roomB = LiveRoom(platform: .huya, roomId: "2", title: "B", nick: "nB", cover: "cB", avatar: "aB", watching: "200", area: "单机", status: .live)
        // toggleFavorite inserts at index 0, so add B then A -> order is [A, B]
        store.toggleFavorite(roomB)
        store.toggleFavorite(roomA)
        // remember inserts at index 0, so remember B then A -> order is [A, B]
        store.remember(roomB)
        store.remember(roomA)

        let baseTime = Date(timeIntervalSince1970: 1_700_000_000)
        let initial = store.preparedLibraryView(
            from: store.favorites,
            sortLiveFirst: true,
            forceRefresh: false,
            maxRefreshCount: store.favorites.count,
            now: baseTime
        )
        XCTAssertEqual(initial.display.map(\.status), [.unknown, .unknown])
        XCTAssertEqual(initial.targetsToRefresh.map(\.roomId), ["1", "2"])

        let freshA = LiveRoom(platform: .bilibili, roomId: "1", title: "", nick: "", cover: "", avatar: "", watching: "50", area: "", status: .offline)
        let freshB = LiveRoom(platform: .huya, roomId: "2", title: "B-live", nick: "", cover: "", avatar: "", watching: "300", area: "", status: .live)
        store.applyRefreshedDetails([freshA, freshB], now: baseTime)

        let favoritesView = store.preparedLibraryView(
            from: store.favorites,
            sortLiveFirst: true,
            forceRefresh: false,
            maxRefreshCount: store.favorites.count,
            now: baseTime.addingTimeInterval(10)
        )
        XCTAssertEqual(favoritesView.display.map(\.roomId), ["2", "1"])
        XCTAssertEqual(favoritesView.display.map(\.status), [.live, .offline])
        XCTAssertTrue(favoritesView.targetsToRefresh.isEmpty)

        let forcedFavorites = store.preparedLibraryView(
            from: store.favorites,
            sortLiveFirst: true,
            forceRefresh: true,
            maxRefreshCount: store.favorites.count,
            now: baseTime.addingTimeInterval(10)
        )
        XCTAssertEqual(forcedFavorites.targetsToRefresh.count, 2)

        let historyView = store.preparedLibraryView(
            from: store.history,
            sortLiveFirst: false,
            forceRefresh: false,
            maxRefreshCount: store.history.count,
            now: baseTime.addingTimeInterval(10)
        )
        XCTAssertEqual(historyView.display.map(\.roomId), ["1", "2"])
        XCTAssertEqual(historyView.display.map(\.status), [.offline, .live])
        XCTAssertEqual(historyView.display[0].title, "A")
        XCTAssertEqual(historyView.display[0].watching, "")
        XCTAssertEqual(historyView.display[1].title, "B-live")
        XCTAssertEqual(historyView.display[1].watching, "300")
    }

    func testPlayerPointerActivityFilterThrottlesWhileVisibleAndWakesImmediatelyWhenHidden() {
        var filter = PlayerPointerActivityFilter(minMoveDistance: 2.0, activeThrottleInterval: 0.40)

        // Initial move while controls hidden emits immediately.
        XCTAssertTrue(filter.shouldEmitMove(at: CGPoint(x: 100, y: 100), controlsVisible: false, now: 1.0))

        // Sub-2pt jitter is ignored even when controls are hidden.
        XCTAssertFalse(filter.shouldEmitMove(at: CGPoint(x: 101.2, y: 100.5), controlsVisible: false, now: 1.1))

        // 100 moves within 0.35s while controls are visible emit 0 times.
        var emitted = 0
        for i in 1...100 {
            let t = 1.0 + Double(i) * 0.0035
            let p = CGPoint(x: 100 + CGFloat(i) * 3, y: 100)
            if filter.shouldEmitMove(at: p, controlsVisible: true, now: t) {
                emitted += 1
            }
        }
        XCTAssertEqual(emitted, 0)

        // First move after >= 0.40s emits once.
        XCTAssertTrue(filter.shouldEmitMove(at: CGPoint(x: 500, y: 100), controlsVisible: true, now: 1.45))
        XCTAssertFalse(filter.shouldEmitMove(at: CGPoint(x: 510, y: 100), controlsVisible: true, now: 1.60))

        // Immediate wake when controls are hidden (even before throttle interval elapses).
        XCTAssertTrue(filter.shouldEmitMove(at: CGPoint(x: 520, y: 100), controlsVisible: false, now: 1.65))
    }

    @MainActor
    func testControlsAutoHideControllerCoalescesHighFrequencyBumpsWithoutRescheduling() {
        var now = 100.0
        var pointer = CGPoint(x: 100, y: 100)
        let controller = ControlsAutoHideController(
            delay: 3.2,
            pollInterval: 1.6,
            clock: { now },
            mouseLocation: { pointer }
        )
        defer { controller.cancel() }

        var hidden = false
        for i in 0..<1_000 {
            now = 100.0 + Double(i) * (2.5 / 999.0)
            controller.bump {
                hidden = true
            }
        }

        XCTAssertEqual(controller.scheduleCount, 1)
        XCTAssertFalse(hidden)

        // Poll at t = 103.2 sees cursor moved (without .mouseMoved events) -> keeps visible & re-arms once.
        now = 103.2
        pointer = CGPoint(x: 150, y: 100)
        controller.handleTimerFired()
        XCTAssertFalse(hidden)
        XCTAssertEqual(controller.scheduleCount, 2)

        // Cursor stationary for 1.6s (< 3.2s delay) -> stays visible & re-arms for remaining 1.6s.
        now = 104.8
        controller.handleTimerFired()
        XCTAssertFalse(hidden)
        XCTAssertEqual(controller.scheduleCount, 3)

        // Hovering cancels the pending auto-hide and prevents firing.
        controller.setHoveringControls(true) { hidden = true }
        now = 107.0
        controller.handleTimerFired()
        XCTAssertFalse(hidden)

        // Leaving hover re-arms cleanly; stationary across delay hides controls.
        controller.setHoveringControls(false) { hidden = true }
        XCTAssertEqual(controller.scheduleCount, 4)
        now = 108.6
        controller.handleTimerFired()
        XCTAssertFalse(hidden)
        now = 110.25
        controller.handleTimerFired()
        XCTAssertTrue(hidden)
    }
}

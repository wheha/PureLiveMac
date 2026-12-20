import XCTest
@testable import PureLiveMac

final class PlaybackSmokeTests: XCTestCase {
    func testBilibiliHighestQualityStartsHardwareDecode() async throws {
        try await assertHardwarePlayback(site: BilibiliSite())
    }

    func testDouyuHighestQualityStartsHardwareDecode() async throws {
        try await assertHardwarePlayback(site: DouyuSite())
    }

    func testHuyaHighestQualityStartsHardwareDecode() async throws {
        try await assertHardwarePlayback(site: HuyaSite())
    }

    func testDouyinHighestQualityStartsHardwareDecode() async throws {
        try await assertHardwarePlayback(site: DouyinSite())
    }

    private func assertHardwarePlayback(site: LiveSite) async throws {
        let rooms = try await site.recommend(page: 1)
        var lastError: Error?
        for room in rooms.prefix(6) {
            do {
                let detail = try await site.detail(for: room)
                guard detail.isLive else { continue }
                let qualities = try await site.qualities(for: detail)
                let best = try XCTUnwrap(SiteRegistry.highestQuality(in: qualities))
                let resolution = try await site.resolve(room: detail, quality: best)
                guard let line = resolution.lines.first(where: { $0.format == .flv }) ?? resolution.lines.first else {
                    continue
                }
                if line.format != .flv {
                    throw XCTSkip("\(site.platform.title) 当前最高画质没有 FLV 线路")
                }
                let playback = try await playFLV(line)
                XCTAssertTrue(playback.status.contains("VideoToolbox"), "\(site.platform.title) 解码状态是 \(playback.status)")
                XCTAssertFalse(playback.status.contains("软件解码"), "\(site.platform.title) 落到了软件解码")
                XCTAssertTrue(playback.audioReady, "\(site.platform.title) 音频没有进入可播放状态")
                XCTAssertGreaterThan(playback.sampleRate, 0, "\(site.platform.title) 没有解析到音频采样率")
                return
            } catch {
                lastError = error
            }
        }
        if let lastError { throw lastError }
        throw XCTSkip("\(site.platform.title) 推荐列表里暂时没有可播房间")
    }

    private func playFLV(_ line: PlayLine) async throws -> (status: String, audioReady: Bool, sampleRate: Int) {
        let player = FLVHardwarePlayer()
        let url = try XCTUnwrap(URL(string: line.url))
        let status = StatusBox()
        player.onStatus = { text in
            Task { await status.set(text) }
        }
        player.onFailure = { message in
            Task { await status.fail(message) }
        }
        player.play(url: url, headers: line.headers)
        defer { player.stop() }

        let deadline = Date().addingTimeInterval(20)
        var videoStatus: String?
        while Date() < deadline {
            if let failure = await status.failure {
                throw SiteError.message(failure)
            }
            if videoStatus == nil, let text = await status.text, text.contains("VideoToolbox") || text.contains("软件解码") {
                videoStatus = text
            }
            if let videoStatus, player.audioReady {
                return (videoStatus, true, player.audioSampleRate)
            }
            try await Task.sleep(nanoseconds: 200_000_000)
        }
        if let videoStatus {
            return (videoStatus, player.audioReady, player.audioSampleRate)
        }
        throw SiteError.message("等待硬解画面超时，当前状态 \(player.codecName)")
    }
}

private actor StatusBox {
    var text: String?
    var failure: String?

    func set(_ value: String) {
        text = value
    }

    func fail(_ value: String) {
        failure = value
    }
}

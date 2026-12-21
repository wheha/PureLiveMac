import AppKit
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
                let playback = try await playWithLibmpv(line)
                XCTAssertTrue(playback.contains("VideoToolbox"), "\(site.platform.title) 解码状态是 \(playback)")
                XCTAssertFalse(playback.contains("软件解码"), "\(site.platform.title) 落到了软件解码")
                return
            } catch {
                lastError = error
            }
        }
        if let lastError { throw lastError }
        throw XCTSkip("\(site.platform.title) 推荐列表里暂时没有可播房间")
    }

    private func playWithLibmpv(_ line: PlayLine) async throws -> String {
        let player = MPVLivePlayer()
        player.forceHeadless = true
        let url = try XCTUnwrap(URL(string: line.url))
        let window = await MainActor.run { () -> NSWindow in
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 640, height: 360),
                styleMask: [.titled],
                backing: .buffered,
                defer: false
            )
            window.contentView?.wantsLayer = true
            window.contentView?.layer?.addSublayer(player.metalLayer)
            player.metalLayer.frame = window.contentView?.bounds ?? .zero
            window.orderFrontRegardless()
            return window
        }
        defer {
            player.shutdown()
            Task { @MainActor in window.orderOut(nil) }
        }

        let status = StatusBox()
        player.onStatus = { text in
            Task { await status.set(text) }
        }
        player.onFailure = { message in
            Task { await status.fail(message) }
        }
        player.play(url: url, headers: line.headers)

        let deadline = Date().addingTimeInterval(25)
        while Date() < deadline {
            if let failure = await status.failure {
                throw SiteError.message(failure)
            }
            if player.hwdecCurrent.lowercased().contains("videotoolbox") {
                return player.decoderText
            }
            try await Task.sleep(nanoseconds: 200_000_000)
        }
        throw SiteError.message("等待 libmpv 画面超时，当前状态 \(player.decoderText)")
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

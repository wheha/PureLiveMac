import XCTest
@testable import PureLiveMac

final class PlaybackReconnectTests: XCTestCase {
    func testBilibiliHighestQualityResumesAfterReResolve() async throws {
        let site = BilibiliSite()
        let rooms = try await site.recommend(page: 1)
        var lastError: Error?
        for room in rooms.prefix(6) {
            do {
                let detail = try await site.detail(for: room)
                guard detail.isLive else { continue }
                let qualities = try await site.qualities(for: detail)
                let best = try XCTUnwrap(SiteRegistry.highestQuality(in: qualities))
                let first = try await site.resolve(room: detail, quality: best)
                let firstLine = try XCTUnwrap(first.lines.first(where: { $0.format == .flv }) ?? first.lines.first)
                guard firstLine.format == .flv else { continue }

                let player = FLVHardwarePlayer()
                let status = ResumeStatusBox()
                player.onStatus = { text in Task { await status.set(text) } }
                player.onFailure = { message in Task { await status.fail(message) } }
                player.play(url: try XCTUnwrap(URL(string: firstLine.url)), headers: firstLine.headers)
                try await waitForDecode(player: player, status: status, label: "first")

                player.stop(keepPicture: true)
                let started = Date()
                let second = try await site.resolve(room: detail, quality: best)
                XCTAssertEqual(second.appliedQualityName, first.appliedQualityName)
                let secondLine = try XCTUnwrap(second.lines.first(where: { $0.format == .flv }) ?? second.lines.first)
                await status.reset()
                player.play(
                    url: try XCTUnwrap(URL(string: secondLine.url)),
                    headers: secondLine.headers,
                    keepPicture: true
                )
                try await waitForDecode(player: player, status: status, label: "reconnect")
                let elapsed = Date().timeIntervalSince(started)
                print(String(format: "RECONNECT bilibili quality=%@ resume=%.2fs", second.appliedQualityName, elapsed))
                XCTAssertLessThan(elapsed, 8, "重新取流后续上画面超过 8 秒")
                player.stop()
                return
            } catch {
                lastError = error
            }
        }
        if let lastError { throw lastError }
        throw XCTSkip("哔哩哔哩推荐列表里暂时没有可播房间")
    }

    private func waitForDecode(player: FLVHardwarePlayer, status: ResumeStatusBox, label: String) async throws {
        let deadline = Date().addingTimeInterval(12)
        while Date() < deadline {
            if let failure = await status.failure {
                throw SiteError.message("\(label): \(failure)")
            }
            if let text = await status.text, text.contains("VideoToolbox") || text.contains("软件解码") {
                return
            }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        throw SiteError.message("\(label) 等待画面超时，当前状态 \(player.codecName)")
    }
}

private actor ResumeStatusBox {
    var text: String?
    var failure: String?

    func set(_ value: String) { text = value }
    func fail(_ value: String) { failure = value }
    func reset() {
        text = nil
        failure = nil
    }
}

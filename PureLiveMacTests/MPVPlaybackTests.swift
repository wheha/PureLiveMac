import AppKit
import Metal
import XCTest
@testable import PureLiveMac

final class MPVPlaybackTests: XCTestCase {
    func testHeaderFieldsSkipUserAgentAndReferer() {
        let fields = MPVLivePlayer.headerFields(from: [
            "User-Agent": "PureLiveMac",
            "Referer": "https://live.bilibili.com/",
            "Origin": "https://www.huya.com",
        ])
        XCTAssertEqual(fields, "Origin: https://www.huya.com")
    }

    func testDecoderDescriptionPrefersVideoToolbox() {
        XCTAssertEqual(
            MPVLivePlayer.decoderDescription(hwdec: "videotoolbox", codec: "h264"),
            "libmpv · VideoToolbox · H264"
        )
        XCTAssertEqual(
            MPVLivePlayer.decoderDescription(hwdec: "no", codec: "hevc"),
            "libmpv · 软件解码 · HEVC"
        )
    }

    func testWindowedSoftwareRendererShowsAFrameOnThisGPU() async throws {
        let deviceName = MTLCreateSystemDefaultDevice()?.name ?? ""
        guard deviceName.localizedCaseInsensitiveContains("Paravirtual") else {
            throw XCTSkip("当前 GPU 走 MoltenVK，不使用软件渲染回退")
        }
        let file = try makeSampleVideo()
        defer { try? FileManager.default.removeItem(at: file) }

        let player = MPVLivePlayer()
        let window = await MainActor.run { () -> NSWindow in
            let window = NSWindow(
                contentRect: NSRect(x: 80, y: 80, width: 640, height: 360),
                styleMask: [.titled],
                backing: .buffered,
                defer: false
            )
            window.contentView?.wantsLayer = true
            window.contentView?.layer?.addSublayer(player.videoLayer)
            player.videoLayer.frame = window.contentView?.bounds ?? .zero
            window.orderFrontRegardless()
            return window
        }
        defer {
            player.shutdown()
            Task { @MainActor in window.orderOut(nil) }
        }

        player.play(url: file, headers: [:])
        let deadline = Date().addingTimeInterval(15)
        while Date() < deadline {
            if player.videoLayer.contents != nil, player.hwdecCurrent.lowercased().contains("videotoolbox") {
                return
            }
            try await Task.sleep(nanoseconds: 200_000_000)
        }
        throw SiteError.message("窗口软件渲染没有画出画面，当前状态 \(player.decoderText)")
    }

    func testLibmpvPlaysLocalH264WithVideoToolbox() async throws {
        let file = try makeSampleVideo()
        defer { try? FileManager.default.removeItem(at: file) }

        let player = MPVLivePlayer()
        player.forceHeadless = true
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
        player.play(url: file, headers: [:])

        let deadline = Date().addingTimeInterval(15)
        while Date() < deadline {
            if let failure = await status.failure {
                throw SiteError.message(failure)
            }
            if player.hwdecCurrent.lowercased().contains("videotoolbox") {
                XCTAssertTrue(
                    player.decoderText.contains("VideoToolbox"),
                    "本地样片解码状态是 \(player.decoderText) / \(player.hwdecCurrent)"
                )
                XCTAssertFalse(player.decoderText.contains("软件解码"))
                return
            }
            try await Task.sleep(nanoseconds: 200_000_000)
        }
        throw SiteError.message("libmpv 等待本地样片超时，当前状态 \(player.decoderText)")
    }

    private func makeSampleVideo() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("purelive-mpv-sample.mp4")
        try? FileManager.default.removeItem(at: url)
        guard let ffmpeg = Self.ffmpegURL() else {
            throw XCTSkip("本机没有可用的 ffmpeg，无法生成 libmpv 样片")
        }
        let process = Process()
        process.executableURL = ffmpeg
        process.arguments = [
            "-y", "-f", "lavfi", "-i", "testsrc=size=640x360:rate=30",
            "-f", "lavfi", "-i", "sine=frequency=1000:sample_rate=48000",
            "-t", "2", "-c:v", "libx264", "-pix_fmt", "yuv420p", "-c:a", "aac",
            url.path,
        ]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0, FileManager.default.fileExists(atPath: url.path) else {
            throw XCTSkip("本机没有可用的 ffmpeg，无法生成 libmpv 样片")
        }
        return url
    }

    private static func ffmpegURL() -> URL? {
        let candidates = [
            "/opt/homebrew/bin/ffmpeg",
            "/usr/local/bin/ffmpeg",
            "/usr/bin/ffmpeg",
        ]
        for path in candidates where FileManager.default.isExecutableFile(atPath: path) {
            return URL(fileURLWithPath: path)
        }
        let which = Process()
        which.executableURL = URL(fileURLWithPath: "/usr/bin/which")
        which.arguments = ["ffmpeg"]
        let pipe = Pipe()
        which.standardOutput = pipe
        which.standardError = FileHandle.nullDevice
        do {
            try which.run()
            which.waitUntilExit()
        } catch {
            return nil
        }
        guard which.terminationStatus == 0 else { return nil }
        let path = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !path.isEmpty, FileManager.default.isExecutableFile(atPath: path) else { return nil }
        return URL(fileURLWithPath: path)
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

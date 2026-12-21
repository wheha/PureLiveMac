import AVFoundation
import Combine
import Foundation

@MainActor
final class PlaybackSession: ObservableObject {
    @Published var statusText = "尚未播放"
    @Published var decoderText = "等待画面"
    @Published var errorText: String?
    @Published var qualityName = ""
    @Published var lineIndex = 0

    let flvPlayer = FLVHardwarePlayer()
    let avPlayer = AVPlayer()

    private(set) var lines: [PlayLine] = []
    private var endObserver: NSObjectProtocol?
    private var room: LiveRoom?
    private var quality: LiveQuality?
    private var renewTask: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?
    private var reconnectAttempt = 0
    private var openedAt = Date()
    private var keepPictureOnNextPlay = false

    init() {
        flvPlayer.onStatus = { [weak self] text in
            self?.decoderText = text
            if text.contains("VideoToolbox") || text.contains("软件解码") {
                self?.reconnectAttempt = 0
            }
        }
        flvPlayer.onFailure = { [weak self] message in
            self?.handleFailure(message)
        }
    }

    func play(resolution: PlayResolution) {
        play(room: room, quality: quality ?? resolution.quality, resolution: resolution)
    }

    func play(room: LiveRoom?, quality: LiveQuality, resolution: PlayResolution) {
        let alreadyPlaying = !qualityName.isEmpty
        self.room = room
        self.quality = quality
        lines = preferredLines(resolution.lines)
        qualityName = resolution.appliedQualityName
        lineIndex = 0
        errorText = nil
        reconnectAttempt = 0
        keepPictureOnNextPlay = alreadyPlaying
        playCurrentLine()
    }

    func selectLine(_ index: Int) {
        guard lines.indices.contains(index) else { return }
        lineIndex = index
        keepPictureOnNextPlay = true
        playCurrentLine()
    }

    func stop() {
        renewTask?.cancel()
        renewTask = nil
        reconnectTask?.cancel()
        reconnectTask = nil
        flvPlayer.stop()
        avPlayer.pause()
        avPlayer.replaceCurrentItem(with: nil)
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
    }

    var usesAVPlayer: Bool {
        guard lines.indices.contains(lineIndex) else { return false }
        return lines[lineIndex].format == .hls
    }

    private func playCurrentLine() {
        let keepPicture = keepPictureOnNextPlay
        keepPictureOnNextPlay = false
        stopPlayers(keepPicture: keepPicture)
        guard lines.indices.contains(lineIndex) else {
            errorText = "没有可播放线路"
            return
        }
        let line = lines[lineIndex]
        openedAt = Date()
        statusText = line.format == .hls ? "系统播放器" : "FLV 硬解"
        decoderText = keepPicture ? "正在续上画面" : "正在打开"
        guard let url = URL(string: line.url) else {
            handleFailure("播放地址无效")
            return
        }
        if line.format == .hls || line.url.lowercased().contains(".m3u8") {
            let asset = AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": line.headers])
            let item = AVPlayerItem(asset: asset)
            avPlayer.replaceCurrentItem(with: item)
            avPlayer.play()
            decoderText = "HLS · VideoToolbox"
            endObserver = NotificationCenter.default.addObserver(
                forName: .AVPlayerItemFailedToPlayToEndTime,
                object: item,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    self?.handleFailure("当前线路播放失败")
                }
            }
        } else {
            flvPlayer.play(url: url, headers: line.headers, keepPicture: keepPicture)
        }
        scheduleRenewal(for: line)
    }

    private func stopPlayers(keepPicture: Bool) {
        renewTask?.cancel()
        renewTask = nil
        flvPlayer.stop(keepPicture: keepPicture)
        avPlayer.pause()
        if !keepPicture {
            avPlayer.replaceCurrentItem(with: nil)
        }
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
    }

    private func handleFailure(_ message: String) {
        // Re-resolve the same quality first. Backup lines from the previous
        // resolve can already be expired, and falling through them adds stall.
        if room != nil, quality != nil {
            reconnect(reason: message)
            return
        }
        let next = lineIndex + 1
        if lines.indices.contains(next) {
            lineIndex = next
            statusText = "正在切换线路"
            keepPictureOnNextPlay = true
            playCurrentLine()
            return
        }
        errorText = message
        decoderText = "播放失败"
    }

    private func reconnect(reason: String) {
        reconnectTask?.cancel()
        reconnectAttempt += 1
        let attempt = reconnectAttempt
        statusText = "正在重新取流"
        decoderText = "正在续上画面"
        errorText = nil
        keepPictureOnNextPlay = true
        flvPlayer.stop(keepPicture: true)
        reconnectTask = Task { [weak self] in
            guard let self else { return }
            let delay = StreamRenewal.retryDelay(attempt: attempt)
            if attempt > 1 {
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            }
            guard !Task.isCancelled else { return }
            await self.refreshCurrentQuality(reason: reason)
        }
    }

    private func refreshCurrentQuality(reason: String) async {
        guard let room, let quality else {
            errorText = reason
            decoderText = "播放失败"
            return
        }
        do {
            let site = SiteRegistry.site(for: room.platform)
            let resolution = try await site.resolve(room: room, quality: quality)
            guard !resolution.lines.isEmpty else {
                throw SiteError.message("没有可播放线路")
            }
            lines = preferredLines(resolution.lines)
            qualityName = resolution.appliedQualityName
            lineIndex = 0
            keepPictureOnNextPlay = true
            playCurrentLine()
        } catch {
            if reconnectAttempt >= 8 {
                errorText = error.localizedDescription
                decoderText = "播放失败"
                return
            }
            reconnect(reason: error.localizedDescription)
        }
    }

    private func scheduleRenewal(for line: PlayLine) {
        renewTask?.cancel()
        guard let url = URL(string: line.url),
              let expiry = StreamRenewal.expiryDate(for: url, openedAt: openedAt) else { return }
        let delay = max(expiry.timeIntervalSinceNow - StreamRenewal.leadTime, 0)
        renewTask = Task { [weak self] in
            if delay > 0 {
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            }
            guard !Task.isCancelled else { return }
            await self?.renewBeforeExpiry()
        }
    }

    private func renewBeforeExpiry() async {
        guard let room, let quality else { return }
        do {
            let site = SiteRegistry.site(for: room.platform)
            let resolution = try await site.resolve(room: room, quality: quality)
            let nextLines = preferredLines(resolution.lines)
            guard let line = nextLines.first, let url = URL(string: line.url) else { return }
            qualityName = resolution.appliedQualityName
            if line.format == .flv, !usesAVPlayer {
                lines = nextLines
                lineIndex = 0
                flvPlayer.renew(url: url, headers: line.headers)
                scheduleRenewal(for: line)
            } else {
                lines = nextLines
                lineIndex = 0
                keepPictureOnNextPlay = true
                playCurrentLine()
            }
        } catch {
            // Keep the current picture moving. If the old URL then dies, the
            // failure path re-resolves the same quality.
        }
    }

    private func preferredLines(_ lines: [PlayLine]) -> [PlayLine] {
        lines.sorted { lhs, rhs in
            if lhs.format != rhs.format {
                return lhs.format == .flv && rhs.format != .flv
            }
            return false
        }
    }
}

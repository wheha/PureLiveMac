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
    @Published var usesAVPlayer = false
    @Published var paused = false
    @Published var volume: Float = 1
    @Published var muted = false

    let flvPlayer = FLVHardwarePlayer()
    private var avPlayerStorage: AVPlayer?

    var avPlayer: AVPlayer {
        if let avPlayerStorage { return avPlayerStorage }
        let player = AVPlayer()
        avPlayerStorage = player
        return player
    }

    private(set) var lines: [PlayLine] = []
    private var endObserver: NSObjectProtocol?
    private var statusObserver: NSKeyValueObservation?
    private var playGeneration = 0
    private var readyWatch: Task<Void, Never>?
    private var triedFLV = false

    init() {
        flvPlayer.onStatus = { [weak self] text in
            self?.decoderText = text
        }
        flvPlayer.onFailure = { [weak self] message in
            self?.fallbackFromSystemPlayer(message)
        }
    }

    func play(resolution: PlayResolution, reopen: Bool = false) {
        lines = resolution.lines
        qualityName = resolution.appliedQualityName
        lineIndex = preferredStartIndex()
        errorText = nil
        paused = false
        playCurrentLine(keepPicture: reopen)
    }

    func togglePause() {
        paused.toggle()
        applyTransport()
    }

    func setVolume(_ value: Float) {
        volume = max(0, min(1, value))
        if volume > 0 { muted = false }
        applyTransport()
    }

    func toggleMute() {
        muted.toggle()
        applyTransport()
    }

    func selectLine(_ index: Int) {
        guard lines.indices.contains(index) else { return }
        lineIndex = index
        playCurrentLine()
    }

    func stop(keepPicture: Bool = false) {
        playGeneration += 1
        readyWatch?.cancel()
        readyWatch = nil
        flvPlayer.stop(removingDisplayedImage: !keepPicture)
        avPlayerStorage?.pause()
        if !keepPicture {
            avPlayerStorage?.replaceCurrentItem(with: nil)
        }
        usesAVPlayer = false
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
        statusObserver?.invalidate()
        statusObserver = nil
        paused = false
    }

    func sleep() {
        stop()
        statusText = "已休眠"
        decoderText = "停止解码"
    }

    private func playCurrentLine(keepPicture: Bool = false) {
        stop(keepPicture: keepPicture)
        guard lines.indices.contains(lineIndex) else {
            errorText = "没有可播放线路"
            return
        }
        let line = lines[lineIndex]
        guard let url = URL(string: line.url) else {
            failOver("播放地址无效")
            return
        }
        triedFLV = false
        // Highest-quality FLV stays on the VideoToolbox display layer.
        // HLS uses AVPlayer only when that line is the one being played.
        if Self.isHLS(line) {
            playHLS(line, url: url)
        } else {
            playFLV(line, url: url, keepPicture: keepPicture)
        }
    }

    private func preferredStartIndex() -> Int {
        if let hevc = lines.firstIndex(where: { Self.isFLV($0) && Self.isHEVC($0) }) {
            return hevc
        }
        if let flv = lines.firstIndex(where: { Self.isFLV($0) }) {
            return flv
        }
        if let hls = lines.firstIndex(where: { Self.isHLS($0) }) {
            return hls
        }
        return 0
    }

    private static func isHLS(_ line: PlayLine) -> Bool {
        line.format == .hls || line.url.lowercased().contains(".m3u8")
    }

    private static func isFLV(_ line: PlayLine) -> Bool {
        line.format == .flv || line.url.lowercased().contains(".flv")
    }

    private static func isHEVC(_ line: PlayLine) -> Bool {
        let codec = (line.codec ?? "").lowercased()
        return codec.contains("hevc") || codec.contains("h265") || codec.contains("hev1")
    }

    private func fallbackFromSystemPlayer(_ message: String) {
        if usesAVPlayer, !triedFLV, let flvIndex = lines.firstIndex(where: { Self.isFLV($0) }),
           let url = URL(string: lines[flvIndex].url) {
            lineIndex = flvIndex
            playFLV(lines[flvIndex], url: url, keepPicture: false)
            return
        }
        failOver(message)
    }

    private func playHLS(_ line: PlayLine, url: URL) {
        readyWatch?.cancel()
        flvPlayer.stop()
        usesAVPlayer = true
        statusText = "系统播放器"
        decoderText = "HLS · VideoToolbox"
        let asset = AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": line.headers])
        let item = AVPlayerItem(asset: asset)
        avPlayer.replaceCurrentItem(with: item)
        applyTransport()
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemFailedToPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.fallbackFromSystemPlayer("当前线路播放失败")
            }
        }
        statusObserver = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            guard item.status == .failed else { return }
            Task { @MainActor in
                self?.fallbackFromSystemPlayer(item.error?.localizedDescription ?? "当前线路播放失败")
            }
        }
        let generation = playGeneration
        readyWatch = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            guard let self, !Task.isCancelled, self.playGeneration == generation, self.usesAVPlayer else { return }
            if self.avPlayer.currentItem?.status != .readyToPlay {
                self.fallbackFromSystemPlayer("系统播放器打开画面超时")
            }
        }
    }

    private func playFLV(_ line: PlayLine, url: URL, keepPicture: Bool = false) {
        readyWatch?.cancel()
        avPlayerStorage?.pause()
        if !keepPicture {
            avPlayerStorage?.replaceCurrentItem(with: nil)
        }
        usesAVPlayer = false
        triedFLV = true
        statusText = "FLV 硬解"
        decoderText = "正在打开"
        flvPlayer.play(url: url, headers: line.headers, keepPicture: keepPicture)
        applyTransport()
    }

    private func applyTransport() {
        let audible = muted ? 0 : volume
        avPlayerStorage?.volume = audible
        avPlayerStorage?.isMuted = muted || volume == 0
        flvPlayer.setVolume(audible)
        if paused {
            avPlayerStorage?.pause()
            flvPlayer.setPaused(true)
        } else if usesAVPlayer {
            avPlayer.play()
            flvPlayer.setPaused(false)
        } else {
            flvPlayer.setPaused(false)
        }
    }

    private func failOver(_ message: String) {
        let next = lineIndex + 1
        if lines.indices.contains(next) {
            lineIndex = next
            statusText = "正在切换线路"
            playCurrentLine()
        } else {
            errorText = message
            decoderText = "播放失败"
        }
    }
}

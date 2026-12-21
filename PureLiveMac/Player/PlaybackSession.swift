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
    @Published var paused = false
    @Published var volume: Float = 1
    @Published var muted = false
    @Published var usesAVPlayer = false
    @Published var usesFLVFallback = false
    @Published var usesLibmpv = false

    private var mpvStorage: MPVLivePlayer?
    private(set) var flvPlayer = FLVHardwarePlayer()
    private var avPlayerStorage: AVPlayer?

    var avPlayer: AVPlayer {
        if let avPlayerStorage { return avPlayerStorage }
        let player = AVPlayer()
        avPlayerStorage = player
        return player
    }

    var mpvPlayer: MPVLivePlayer {
        if let mpvStorage { return mpvStorage }
        let player = MPVLivePlayer()
        player.onStatus = { [weak self] text in
            self?.decoderText = text
        }
        player.onFailure = { [weak self] message in
            self?.handleFailure(message)
        }
        mpvStorage = player
        return player
    }

    private(set) var lines: [PlayLine] = []
    private var endObserver: NSObjectProtocol?
    private var statusObserver: NSKeyValueObservation?
    private var playGeneration = 0
    private var readyWatch: Task<Void, Never>?
    private var triedLibmpv = false
    private var triedFLV = false

    init() {
        bindFLVPlayer()
    }

    private func bindFLVPlayer() {
        flvPlayer.onStatus = { [weak self] text in
            self?.decoderText = text
        }
        flvPlayer.onFailure = { [weak self] message in
            self?.fallbackFromSystemPlayer(message)
        }
    }

    func play(resolution: PlayResolution) {
        lines = resolution.lines
        qualityName = resolution.appliedQualityName
        lineIndex = preferredStartIndex()
        errorText = nil
        paused = false
        playCurrentLine()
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

    func stop() {
        playGeneration += 1
        readyWatch?.cancel()
        readyWatch = nil
        mpvStorage?.stop()
        flvPlayer.stop()
        avPlayerStorage?.pause()
        avPlayerStorage?.replaceCurrentItem(with: nil)
        usesAVPlayer = false
        usesFLVFallback = false
        usesLibmpv = false
        paused = false
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
        statusObserver?.invalidate()
        statusObserver = nil
    }

    func sleep() {
        stop()
        mpvStorage?.shutdown()
        mpvStorage = nil
        flvPlayer = FLVHardwarePlayer()
        bindFLVPlayer()
        avPlayerStorage = nil
        statusText = "已休眠"
        decoderText = "停止解码"
    }

    private func playCurrentLine() {
        stop()
        guard lines.indices.contains(lineIndex) else {
            errorText = "没有可播放线路"
            return
        }
        let line = lines[lineIndex]
        guard let url = URL(string: line.url) else {
            handleFailure("播放地址无效")
            return
        }
        triedLibmpv = false
        triedFLV = false
        let isHLS = Self.isHLS(line)
        // Highest-quality FLV stays on the VideoToolbox display layer.
        // HLS uses AVPlayer only when that line is the one being played.
        // Measured HLS Energy Impact was higher on this Mac, so FLV stays first.
        if isHLS {
            playHLSFallback(line, url: url)
        } else {
            playFLVFallback(line, url: url)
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

    private func playLibmpv(_ line: PlayLine, url: URL) {
        triedLibmpv = true
        readyWatch?.cancel()
        flvPlayer.stop()
        avPlayerStorage?.pause()
        avPlayerStorage?.replaceCurrentItem(with: nil)
        usesAVPlayer = false
        usesFLVFallback = false
        usesLibmpv = true
        statusText = "libmpv"
        decoderText = "正在打开"
        let generation = playGeneration
        mpvPlayer.play(url: url, headers: line.headers)
        applyTransport()
        readyWatch = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 12_000_000_000)
            guard let self, !Task.isCancelled, self.playGeneration == generation else { return }
            if !self.mpvPlayer.isReady && !self.usesAVPlayer && !self.usesFLVFallback {
                self.handleFailure("libmpv 打开画面超时")
            }
        }
    }

    private func fallbackFromSystemPlayer(_ message: String) {
        if usesAVPlayer, !triedFLV, let flvIndex = lines.firstIndex(where: { Self.isFLV($0) }),
           let url = URL(string: lines[flvIndex].url) {
            lineIndex = flvIndex
            playFLVFallback(lines[flvIndex], url: url)
            return
        }
        guard lines.indices.contains(lineIndex), let url = URL(string: lines[lineIndex].url) else {
            failOver(message)
            return
        }
        if !triedLibmpv {
            playLibmpv(lines[lineIndex], url: url)
            return
        }
        failOver(message)
    }

    private func playHLSFallback(_ line: PlayLine, url: URL) {
        readyWatch?.cancel()
        mpvStorage?.stop()
        flvPlayer.stop()
        usesAVPlayer = true
        usesFLVFallback = false
        usesLibmpv = false
        statusText = "系统播放器"
        decoderText = "HLS · VideoToolbox"
        let asset = AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": line.headers])
        let item = AVPlayerItem(asset: asset)
        avPlayer.replaceCurrentItem(with: item)
        avPlayer.play()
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
        applyTransport()
    }

    private func playFLVFallback(_ line: PlayLine, url: URL) {
        readyWatch?.cancel()
        mpvStorage?.stop()
        avPlayerStorage?.pause()
        avPlayerStorage?.replaceCurrentItem(with: nil)
        usesAVPlayer = false
        usesFLVFallback = true
        usesLibmpv = false
        triedFLV = true
        statusText = "FLV 硬解"
        decoderText = "正在打开"
        flvPlayer.play(url: url, headers: line.headers)
        applyTransport()
    }

    private func handleFailure(_ message: String) {
        guard lines.indices.contains(lineIndex) else {
            errorText = message
            decoderText = "播放失败"
            return
        }
        failOver(message)
    }

    private func applyTransport() {
        let audible = muted ? 0 : volume
        avPlayerStorage?.volume = audible
        avPlayerStorage?.isMuted = muted || volume == 0
        flvPlayer.setVolume(audible)
        mpvStorage?.setVolume(audible)
        mpvStorage?.setMuted(muted || volume == 0)
        if paused {
            avPlayerStorage?.pause()
            flvPlayer.setPaused(true)
            mpvStorage?.setPaused(true)
        } else if usesAVPlayer {
            avPlayer.play()
            flvPlayer.setPaused(false)
            mpvStorage?.setPaused(false)
        } else {
            flvPlayer.setPaused(false)
            mpvStorage?.setPaused(false)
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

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

    let mpvPlayer = MPVLivePlayer()
    private(set) var flvPlayer = FLVHardwarePlayer()
    private(set) var avPlayer = AVPlayer()

    private(set) var lines: [PlayLine] = []
    private var endObserver: NSObjectProtocol?
    private var playGeneration = 0
    private var readyWatch: Task<Void, Never>?
    private var triedLibmpv = false

    init() {
        mpvPlayer.onStatus = { [weak self] text in
            self?.decoderText = text
        }
        mpvPlayer.onFailure = { [weak self] message in
            self?.handleFailure(message)
        }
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
        lineIndex = 0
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
        mpvPlayer.stop()
        flvPlayer.stop()
        avPlayer.pause()
        avPlayer.replaceCurrentItem(with: nil)
        usesAVPlayer = false
        usesFLVFallback = false
        paused = false
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
    }

    func sleep() {
        stop()
        mpvPlayer.shutdown()
        flvPlayer = FLVHardwarePlayer()
        bindFLVPlayer()
        avPlayer = AVPlayer()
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
        let isHLS = line.format == .hls || line.url.lowercased().contains(".m3u8")
        // System VideoToolbox display is the low-power path on both this VM and
        // a physical Mac. libmpv stays as the fallback if that path fails.
        if isHLS {
            playHLSFallback(line, url: url)
        } else {
            playFLVFallback(line, url: url)
        }
    }

    private func playLibmpv(_ line: PlayLine, url: URL) {
        triedLibmpv = true
        readyWatch?.cancel()
        flvPlayer.stop()
        avPlayer.pause()
        avPlayer.replaceCurrentItem(with: nil)
        usesAVPlayer = false
        usesFLVFallback = false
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
        mpvPlayer.stop()
        flvPlayer.stop()
        usesAVPlayer = true
        usesFLVFallback = false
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
        applyTransport()
    }

    private func playFLVFallback(_ line: PlayLine, url: URL) {
        readyWatch?.cancel()
        mpvPlayer.stop()
        avPlayer.pause()
        avPlayer.replaceCurrentItem(with: nil)
        usesAVPlayer = false
        usesFLVFallback = true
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
        avPlayer.volume = audible
        avPlayer.isMuted = muted || volume == 0
        flvPlayer.setVolume(audible)
        mpvPlayer.setVolume(audible)
        mpvPlayer.setMuted(muted || volume == 0)
        if paused {
            avPlayer.pause()
            flvPlayer.setPaused(true)
            mpvPlayer.setPaused(true)
        } else if usesAVPlayer {
            avPlayer.play()
            flvPlayer.setPaused(false)
            mpvPlayer.setPaused(false)
        } else {
            flvPlayer.setPaused(false)
            mpvPlayer.setPaused(false)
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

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

    let flvPlayer = FLVHardwarePlayer()
    let avPlayer = AVPlayer()

    private(set) var lines: [PlayLine] = []
    private var endObserver: NSObjectProtocol?

    init() {
        flvPlayer.onStatus = { [weak self] text in
            self?.decoderText = text
        }
        flvPlayer.onFailure = { [weak self] message in
            self?.failOver(message)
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
        flvPlayer.stop()
        avPlayer.pause()
        avPlayer.replaceCurrentItem(with: nil)
        paused = false
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
    }

    func sleep() {
        stop()
        statusText = "已休眠"
        decoderText = "停止解码"
    }

    var usesAVPlayer: Bool {
        guard lines.indices.contains(lineIndex) else { return false }
        return lines[lineIndex].format == .hls
    }

    private func playCurrentLine() {
        stop()
        guard lines.indices.contains(lineIndex) else {
            errorText = "没有可播放线路"
            return
        }
        let line = lines[lineIndex]
        statusText = line.format == .hls ? "系统播放器" : "FLV 硬解"
        decoderText = "正在打开"
        guard let url = URL(string: line.url) else {
            failOver("播放地址无效")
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
                    self?.failOver("当前线路播放失败")
                }
            }
        } else {
            flvPlayer.play(url: url, headers: line.headers)
        }
        applyTransport()
    }

    private func applyTransport() {
        let audible = muted ? 0 : volume
        avPlayer.volume = audible
        avPlayer.isMuted = muted || volume == 0
        flvPlayer.setVolume(audible)
        if paused {
            avPlayer.pause()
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

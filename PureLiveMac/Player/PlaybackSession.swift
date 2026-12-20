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
    @Published var isPaused = false
    @Published var volume: Float = 1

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
        playCurrentLine()
    }

    func selectLine(_ index: Int) {
        guard lines.indices.contains(index) else { return }
        lineIndex = index
        playCurrentLine()
    }

    func togglePaused() {
        setPaused(!isPaused)
    }

    func setPaused(_ paused: Bool) {
        isPaused = paused
        if usesAVPlayer {
            if paused { avPlayer.pause() } else { avPlayer.play() }
        } else {
            flvPlayer.setPaused(paused)
        }
    }

    func setVolume(_ value: Float) {
        volume = min(max(value, 0), 1)
        avPlayer.volume = volume
        flvPlayer.setVolume(volume)
    }

    func stop() {
        isPaused = false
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
            avPlayer.volume = volume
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
            flvPlayer.setVolume(volume)
            flvPlayer.play(url: url, headers: line.headers)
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

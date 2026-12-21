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
    @Published var firstFrameMilliseconds: Int?
    @Published var droppedFrames = 0
    @Published var totalFrames = 0

    let flvPlayer = FLVHardwarePlayer()
    let avPlayer = AVPlayer()

    private(set) var lines: [PlayLine] = []
    private var endObserver: NSObjectProtocol?
    private var metricsObserver: NSKeyValueObservation?
    private var playStartedAt: Date?

    init() {
        flvPlayer.onStatus = { [weak self] text in
            self?.decoderText = text
        }
        flvPlayer.onFailure = { [weak self] message in
            self?.failOver(message)
        }
        flvPlayer.onMetrics = { [weak self] first, dropped, total in
            self?.firstFrameMilliseconds = first
            self?.droppedFrames = dropped
            self?.totalFrames = total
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

    func stop() {
        flvPlayer.stop()
        avPlayer.pause()
        avPlayer.replaceCurrentItem(with: nil)
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
        metricsObserver = nil
        playStartedAt = nil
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
        firstFrameMilliseconds = nil
        droppedFrames = 0
        totalFrames = 0
        playStartedAt = Date()
        guard let url = URL(string: line.url) else {
            failOver("播放地址无效")
            return
        }
        if line.format == .hls || line.url.lowercased().contains(".m3u8") {
            let asset = AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": line.headers])
            let item = AVPlayerItem(asset: asset)
            avPlayer.replaceCurrentItem(with: item)
            avPlayer.automaticallyWaitsToMinimizeStalling = true
            avPlayer.play()
            decoderText = "HLS · VideoToolbox"
            metricsObserver = item.observe(\.isPlaybackLikelyToKeepUp, options: [.new]) { [weak self] item, _ in
                Task { @MainActor in
                    self?.noteHLSMetrics(item)
                }
            }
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
    }

    private func noteHLSMetrics(_ item: AVPlayerItem) {
        if firstFrameMilliseconds == nil, item.status == .readyToPlay, let playStartedAt {
            firstFrameMilliseconds = Int(Date().timeIntervalSince(playStartedAt) * 1000)
        }
        if let event = item.accessLog()?.events.last {
            droppedFrames = Int(event.numberOfDroppedVideoFrames)
            totalFrames = droppedFrames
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

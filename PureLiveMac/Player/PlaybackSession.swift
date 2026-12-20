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

    let mpvPlayer = MPVLivePlayer()
    let avPlayer = AVPlayer()

    private(set) var lines: [PlayLine] = []
    private var endObserver: NSObjectProtocol?
    private var playGeneration = 0
    private var readyWatch: Task<Void, Never>?

    init() {
        mpvPlayer.onStatus = { [weak self] text in
            self?.decoderText = text
        }
        mpvPlayer.onFailure = { [weak self] message in
            self?.handleFailure(message)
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
        playGeneration += 1
        readyWatch?.cancel()
        readyWatch = nil
        mpvPlayer.stop()
        avPlayer.pause()
        avPlayer.replaceCurrentItem(with: nil)
        usesAVPlayer = false
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
    }

    private func playCurrentLine() {
        stop()
        guard lines.indices.contains(lineIndex) else {
            errorText = "没有可播放线路"
            return
        }
        let line = lines[lineIndex]
        statusText = "libmpv"
        decoderText = "正在打开"
        usesAVPlayer = false
        guard let url = URL(string: line.url) else {
            handleFailure("播放地址无效")
            return
        }
        let generation = playGeneration
        mpvPlayer.play(url: url, headers: line.headers)
        readyWatch = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 12_000_000_000)
            guard let self, !Task.isCancelled, self.playGeneration == generation else { return }
            if !self.mpvPlayer.isReady && !self.usesAVPlayer {
                self.handleFailure("libmpv 打开画面超时")
            }
        }
    }

    private func playHLSFallback(_ line: PlayLine, url: URL) {
        readyWatch?.cancel()
        mpvPlayer.stop()
        usesAVPlayer = true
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
                self?.failOver("当前线路播放失败")
            }
        }
    }

    private func handleFailure(_ message: String) {
        guard lines.indices.contains(lineIndex) else {
            errorText = message
            decoderText = "播放失败"
            return
        }
        let line = lines[lineIndex]
        let isHLS = line.format == .hls || line.url.lowercased().contains(".m3u8")
        if isHLS && !usesAVPlayer, let url = URL(string: line.url) {
            playHLSFallback(line, url: url)
            return
        }
        failOver(message)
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

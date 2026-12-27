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
    @Published var volume: Float = AppPreferences.shared.defaultVolume
    @Published var muted = false
    @Published var isCatchingUp = false
    @Published var aspectFill: Bool = AppPreferences.shared.preferredAspectFill
    @Published var stats = PlaybackMetricsSnapshot()

    let flvPlayer = FLVHardwarePlayer()
    let pipManager = PiPManager()
    private var avPlayerStorage: AVPlayer?

    var avPlayer: AVPlayer {
        if let avPlayerStorage { return avPlayerStorage }
        let player = AVPlayer()
        avPlayerStorage = player
        return player
    }

    private(set) var lines: [PlayLine] = []
    private var renewLine: (() async throws -> PlayLine?)?
    private var endObserver: NSObjectProtocol?
    private var statusObserver: NSKeyValueObservation?
    private var playGeneration = 0
    private var readyWatch: Task<Void, Never>?
    private var leaseTask: Task<Void, Never>?
    private var statsTask: Task<Void, Never>?
    private var statsEnabled = false
    private var triedFLV = false
    private var retriedCurrentLine = false

    init() {
        flvPlayer.setLatencyProfile(AppPreferences.shared.latencyProfile)
        flvPlayer.setAspectFill(aspectFill)
        flvPlayer.onStatus = { [weak self] text in
            self?.decoderText = text
        }
        flvPlayer.onCatchingUpChanged = { [weak self] catchingUp in
            self?.isCatchingUp = catchingUp
        }
        flvPlayer.onStreamHealthy = { [weak self] in
            self?.retriedCurrentLine = false
        }
        flvPlayer.onFailure = { [weak self] message in
            self?.handlePlaybackFailure(message)
        }
    }

    func play(resolution: PlayResolution, renewLine: (() async throws -> PlayLine?)? = nil) {
        self.lines = resolution.lines
        self.renewLine = renewLine
        self.qualityName = resolution.appliedQualityName
        self.lineIndex = preferredStartIndex()
        self.errorText = nil
        self.paused = false
        self.retriedCurrentLine = false
        flvPlayer.setLatencyProfile(AppPreferences.shared.latencyProfile)
        flvPlayer.setAspectFill(aspectFill)
        playCurrentLine()
    }

    func togglePause() {
        paused.toggle()
        applyTransport()
        pipManager.invalidatePlaybackState()
    }

    func setPaused(_ value: Bool) {
        guard paused != value else { return }
        paused = value
        applyTransport()
        pipManager.invalidatePlaybackState()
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

    func toggleAspectFill() {
        aspectFill.toggle()
        flvPlayer.setAspectFill(aspectFill)
    }

    func setAspectFill(_ fill: Bool) {
        guard aspectFill != fill else { return }
        aspectFill = fill
        flvPlayer.setAspectFill(fill)
    }

    func setLatencyProfile(_ profile: LatencyProfile) {
        flvPlayer.setLatencyProfile(profile)
    }

    func jumpToLiveEdge() {
        if usesAVPlayer {
            if let item = avPlayerStorage?.currentItem {
                let end = item.seekableTimeRanges.last?.timeRangeValue.end
                if let end, end.isNumeric {
                    avPlayerStorage?.seek(to: end, toleranceBefore: .zero, toleranceAfter: .zero)
                }
            }
        } else {
            flvPlayer.jumpToLiveEdge()
        }
    }

    func reloadCurrentLine() {
        errorText = nil
        paused = false
        retriedCurrentLine = false
        playCurrentLine()
    }

    func selectLine(_ index: Int) {
        guard lines.indices.contains(index) else { return }
        lineIndex = index
        retriedCurrentLine = false
        playCurrentLine()
    }

    func setStatsEnabled(_ enabled: Bool) {
        guard statsEnabled != enabled else { return }
        statsEnabled = enabled
        statsTask?.cancel()
        statsTask = nil
        guard enabled else { return }
        statsTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.refreshStatsOnce()
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }

    func stop() {
        playGeneration += 1
        readyWatch?.cancel()
        readyWatch = nil
        leaseTask?.cancel()
        leaseTask = nil
        flvPlayer.stop()
        avPlayerStorage?.pause()
        avPlayerStorage?.replaceCurrentItem(with: nil)
        usesAVPlayer = false
        isCatchingUp = false
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
        statusObserver?.invalidate()
        statusObserver = nil
        paused = false
    }

    func sleep() {
        setStatsEnabled(false)
        stop()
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
            failOver("播放地址无效")
            return
        }
        triedFLV = false
        errorText = nil
        if Self.isHLS(line) {
            playHLS(line, url: url)
        } else {
            playFLV(line, url: url)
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
        return codec.contains("hevc") || codec.contains("h265") || codec.contains("hev1") || codec.contains("hvc1")
    }

    private func handlePlaybackFailure(_ message: String) {
        if usesAVPlayer {
            if !triedFLV, let flvIndex = lines.firstIndex(where: { Self.isFLV($0) }),
               let url = URL(string: lines[flvIndex].url) {
                lineIndex = flvIndex
                playFLV(lines[flvIndex], url: url)
                return
            }
            failOver(message)
            return
        }

        // Transient FLV drop: retry current line once (refreshing URL if possible) before failover.
        if !retriedCurrentLine, lines.indices.contains(lineIndex) {
            retriedCurrentLine = true
            let generation = playGeneration
            statusText = "正在重连"
            decoderText = "重新连接中"
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 800_000_000)
                guard let self, !Task.isCancelled, self.playGeneration == generation else { return }
                if let renewLine = self.renewLine,
                   let fresh = try? await renewLine(),
                   self.playGeneration == generation,
                   let freshURL = URL(string: fresh.url) {
                    self.lines[self.lineIndex] = fresh
                    self.playFLV(fresh, url: freshURL)
                    return
                }
                guard self.playGeneration == generation, self.lines.indices.contains(self.lineIndex),
                      let url = URL(string: self.lines[self.lineIndex].url) else { return }
                self.playFLV(self.lines[self.lineIndex], url: url)
            }
            return
        }

        failOver(message)
    }

    private func playHLS(_ line: PlayLine, url: URL) {
        readyWatch?.cancel()
        leaseTask?.cancel()
        flvPlayer.stop()
        usesAVPlayer = true
        statusText = "HLS 低延迟"
        decoderText = "HLS · VideoToolbox"
        let asset = AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": line.headers])
        let item = AVPlayerItem(asset: asset)
        item.preferredForwardBufferDuration = 1.5
        item.automaticallyPreservesTimeOffsetFromLive = true
        item.canUseNetworkResourcesForLiveStreamingWhilePaused = false
        item.audioTimePitchAlgorithm = .timeDomain
        avPlayer.replaceCurrentItem(with: item)
        applyTransport()
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemFailedToPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.handlePlaybackFailure("当前线路播放失败")
            }
        }
        statusObserver = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            guard item.status == .failed else { return }
            Task { @MainActor in
                self?.handlePlaybackFailure(item.error?.localizedDescription ?? "当前线路播放失败")
            }
        }
        let generation = playGeneration
        readyWatch = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            guard let self, !Task.isCancelled, self.playGeneration == generation, self.usesAVPlayer else { return }
            if self.avPlayer.currentItem?.status != .readyToPlay {
                self.handlePlaybackFailure("系统播放器打开画面超时")
            }
        }
    }

    private func playFLV(_ line: PlayLine, url: URL) {
        readyWatch?.cancel()
        avPlayerStorage?.pause()
        avPlayerStorage?.replaceCurrentItem(with: nil)
        usesAVPlayer = false
        triedFLV = true
        statusText = "FLV 硬解"
        decoderText = "正在打开"
        flvPlayer.play(url: url, headers: line.headers)
        applyTransport()
        scheduleLeaseRenewalIfNeeded(for: line)
    }

    private func scheduleLeaseRenewalIfNeeded(for line: PlayLine) {
        leaseTask?.cancel()
        leaseTask = nil
        guard let lease = line.leaseDuration, lease > 30, renewLine != nil else { return }
        let generation = playGeneration
        leaseTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(lease * 1_000_000_000))
            guard let self, !Task.isCancelled, self.playGeneration == generation, !self.usesAVPlayer else { return }
            guard let fresh = try? await self.renewLine?(),
                  self.playGeneration == generation,
                  Self.isFLV(fresh),
                  let freshURL = URL(string: fresh.url) else {
                // Retry in 20s if renewal call failed transiently.
                self.scheduleLeaseRetry(generation: generation)
                return
            }
            if self.lines.indices.contains(self.lineIndex) {
                self.lines[self.lineIndex] = fresh
            }
            self.flvPlayer.seamlessSwitch(url: freshURL, headers: fresh.headers) { [weak self] _ in
                Task { @MainActor in
                    guard let self, self.playGeneration == generation else { return }
                    self.scheduleLeaseRenewalIfNeeded(for: fresh)
                }
            }
        }
    }

    private func scheduleLeaseRetry(generation: Int) {
        leaseTask?.cancel()
        leaseTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 20_000_000_000)
            guard let self, !Task.isCancelled, self.playGeneration == generation, !self.usesAVPlayer else { return }
            guard let fresh = try? await self.renewLine?(),
                  self.playGeneration == generation,
                  Self.isFLV(fresh),
                  let freshURL = URL(string: fresh.url) else {
                return
            }
            if self.lines.indices.contains(self.lineIndex) {
                self.lines[self.lineIndex] = fresh
            }
            self.flvPlayer.seamlessSwitch(url: freshURL, headers: fresh.headers) { [weak self] _ in
                Task { @MainActor in
                    guard let self, self.playGeneration == generation else { return }
                    self.scheduleLeaseRenewalIfNeeded(for: fresh)
                }
            }
        }
    }

    private func refreshStatsOnce() async {
        if usesAVPlayer {
            let size = avPlayerStorage?.currentItem?.presentationSize ?? .zero
            let logEvent = avPlayerStorage?.currentItem?.accessLog()?.events.last
            var bufferSec = 0.0
            if let item = avPlayerStorage?.currentItem, let range = item.loadedTimeRanges.last?.timeRangeValue {
                let current = CMTimeGetSeconds(item.currentTime())
                let end = CMTimeGetSeconds(CMTimeRangeGetEnd(range))
                if current.isFinite && end.isFinite {
                    bufferSec = max(0, end - current)
                }
            }
            stats = PlaybackMetricsSnapshot(
                codecLabel: decoderText,
                formatLabel: "HLS",
                width: Int(size.width.rounded()),
                height: Int(size.height.rounded()),
                fps: 0,
                bitrateKbps: (logEvent?.observedBitrate ?? 0) / 1000.0,
                bufferSeconds: bufferSec,
                playbackRate: avPlayerStorage?.rate ?? 0,
                droppedFrames: logEvent?.numberOfDroppedVideoFrames ?? 0,
                totalFrames: 0,
                firstFrameMs: nil,
                isHardwareDecoded: true,
                isCatchingUp: false
            )
        } else {
            stats = await flvPlayer.snapshotMetrics()
        }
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
            retriedCurrentLine = false
            statusText = "正在切换线路"
            playCurrentLine()
        } else {
            errorText = message
            decoderText = "播放失败"
        }
    }
}

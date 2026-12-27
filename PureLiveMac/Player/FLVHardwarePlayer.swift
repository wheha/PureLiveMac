import AVFoundation
import CoreMedia
import Foundation
import QuartzCore

/// Plays HTTP-FLV directly through macOS VideoToolbox and AVSampleBufferDisplayLayer.
/// Uses a single serial demux queue, cached format descriptions, paced renderer feeding
/// (0.45s–0.85s lead), locked 1.00× playback rate, and pre-buffered atomic keyframe snaps.
final class FLVHardwarePlayer: NSObject, @unchecked Sendable {
    let displayLayer = AVSampleBufferDisplayLayer()
    private let videoRenderer: AVSampleBufferVideoRenderer
    private let audioRenderer = AVSampleBufferAudioRenderer()
    private let synchronizer = AVSampleBufferRenderSynchronizer()

    private let demuxQueue = DispatchQueue(label: "app.purelive.flv.demux", qos: .userInitiated)
    private lazy var delegateQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "app.purelive.flv.net"
        queue.maxConcurrentOperationCount = 1
        queue.underlyingQueue = demuxQueue
        return queue
    }()
    private let sessionDelegate = WeakFLVSessionDelegate()

    // Guards tiny cross-thread status snapshots read by UI/tests.
    private let stateLock = NSLock()
    private var _codecName = "VideoToolbox"
    private var _audioReady = false
    private var _audioSampleRate = 0

    var codecName: String {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _codecName
    }

    var audioReady: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _audioReady
    }

    var audioSampleRate: Int {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _audioSampleRate
    }

    var onStatus: ((String) -> Void)?
    var onFailure: ((String) -> Void)?
    var onCatchingUpChanged: ((Bool) -> Void)?
    var onStreamHealthy: (() -> Void)?

    // MARK: - Demux-queue-confined state

    private var effectiveVideoRendererLeadMs: Int64 { max(1_500, maxObservedCTSMs + 1_000) }
    private var effectiveAudioRendererLeadMs: Int64 { max(1_600, effectiveVideoRendererLeadMs + 100) }
    private let emergencyVideoQueueCap = 1_200

    private var urlSession: URLSession?
    private var activeTask: URLSessionDataTask?
    private var activeGeneration: UInt64 = 0
    private var currentURL: URL?
    private var currentHeaders: [String: String] = [:]

    private var flvBuffer = FLVByteBuffer()
    private var flvHeaderParsed = false
    private var timestampNormalizer = FLVTimestampNormalizer()
    private var syncController = LiveSyncController(profile: .ultraLow)
    private var primingBuffer = LivePrimingBuffer<BufferedMediaPacket>()
    private var primingTimer: DispatchSourceTimer?
    private var feedTimer: DispatchSourceTimer?
    private var syncTimer: DispatchSourceTimer?

    private var videoQueue = PacketQueue<BufferedMediaPacket>()
    private var audioQueue = PacketQueue<BufferedMediaPacket>()

    private var videoFormat: CMVideoFormatDescription?
    private var lastVideoConfigData: Data?
    private var videoCodec: FLVVideoCodec?
    private var videoDimensions = CMVideoDimensions(width: 0, height: 0)
    private var audioFormat: CMAudioFormatDescription?
    private var lastAudioConfigData: Data?
    private var audioClock = AACSampleClock(sampleRate: 48_000, framesPerPacket: 1_024)

    private var started = false
    private var paused = false
    private var pausedAt: TimeInterval?
    private var volume: Float = 1.0
    private var waitingForKeyframe = true
    private var snapRequested = false
    private var snapRequestedAt: TimeInterval = 0
    private var lastVideoDTSMs: Int64?
    private var latestVideoDTSMs: Int64?
    private var latestVideoPTSMs: Int64?
    private var maxObservedCTSMs: Int64 = 0
    private var minObservedCTSMs: Int64 = 0
    private var lastKeyframeDTSMs: Int64?
    private var lastVideoPacketArrivalAt: TimeInterval?
    private var playbackResumedAt: TimeInterval = 0
    private var chunkParsedVideoFrame = false
    private var lastReportedBuffering = false
    private var streamHealthyReported = false
    private var lastAudioReadyReported = false
    private var isTaskSuspended = false
    private var isRequestingVideoReady = false

    // Seamless background renewal (splice) state
    private var standbyTask: URLSessionDataTask?
    private var standbyGeneration: UInt64 = 0
    private var standbyBuffer = FLVByteBuffer()
    private var standbyHeaderParsed = false
    private var standbyVideoConfigData: Data?
    private var standbyVideoFormat: CMVideoFormatDescription?
    private var standbyVideoCodec: FLVVideoCodec?
    private var standbyAudioConfigData: Data?
    private var standbyAudioFormat: CMAudioFormatDescription?
    private var standbyTimeoutWork: DispatchWorkItem?
    private var standbySwitchCompletion: ((Bool) -> Void)?

    // Lightweight rolling telemetry (read on demand only; zero disk writes)
    private var playStartedAt: TimeInterval = 0
    private var firstFrameMs: Int?
    private var fpsWindowStart: TimeInterval = 0
    private var fpsWindowFrames = 0
    private var measuredFPS: Double = 0
    private var bitrateWindowStart: TimeInterval = 0
    private var bitrateWindowBytes = 0
    private var measuredBitrateKbps: Double = 0

    private var audioFlushObserver: NSObjectProtocol?
    private var videoFlushObserver: NSObjectProtocol?
    private var decodeFailureObserver: NSObjectProtocol?

    private struct BufferedMediaPacket {
        let isVideo: Bool
        let dtsMs: Int64
        let ptsMs: Int64
        let keyframe: Bool
        let data: Data
        let videoFormat: CMVideoFormatDescription?
        let audioFormat: CMAudioFormatDescription?
    }

    override init() {
        videoRenderer = displayLayer.sampleBufferRenderer
        super.init()
        sessionDelegate.owner = self
        displayLayer.videoGravity = .resizeAspect
        displayLayer.isOpaque = true
        displayLayer.backgroundColor = CGColor.black
        displayLayer.preventsDisplaySleepDuringVideoPlayback = true
        audioRenderer.audioTimePitchAlgorithm = .timeDomain
        // Enqueue exclusively through videoRenderer / audioRenderer so decoded
        // frames stay off the main thread and share synchronizer's timebase.
        synchronizer.addRenderer(videoRenderer)
        synchronizer.addRenderer(audioRenderer)
        installRendererObservers()
    }

    deinit {
        if let audioFlushObserver { NotificationCenter.default.removeObserver(audioFlushObserver) }
        if let videoFlushObserver { NotificationCenter.default.removeObserver(videoFlushObserver) }
        if let decodeFailureObserver { NotificationCenter.default.removeObserver(decodeFailureObserver) }
        stopSynchronously()
    }

    func setLatencyProfile(_ profile: LatencyProfile) {
        demuxQueue.async { [weak self] in
            self?.syncController.updateProfile(profile)
        }
    }

    func setAspectFill(_ fill: Bool) {
        let gravity: AVLayerVideoGravity = fill ? .resizeAspectFill : .resizeAspect
        if Thread.isMainThread {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            displayLayer.videoGravity = gravity
            CATransaction.commit()
        } else {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                self.displayLayer.videoGravity = gravity
                CATransaction.commit()
            }
        }
    }

    func play(url: URL, headers: [String: String]) {
        demuxQueue.async { [weak self] in
            self?.startStreamOnQueue(url: url, headers: headers, preserveDisplayedImage: false)
        }
    }

    func stop() {
        demuxQueue.async { [weak self] in
            self?.stopOnQueue(removeDisplayedImage: true)
        }
    }

    func setPaused(_ newPaused: Bool) {
        demuxQueue.async { [weak self] in
            guard let self else { return }
            guard self.paused != newPaused else { return }
            self.paused = newPaused
            if newPaused {
                self.pausedAt = CACurrentMediaTime()
                self.synchronizer.rate = 0
                self.cancelFeedTimer()
                self.cancelSyncTimer()
                self.suspendActiveTaskIfNeeded()
                self.publishBuffering(false)
            } else {
                let pausedDuration = self.pausedAt.map { CACurrentMediaTime() - $0 } ?? 0
                self.pausedAt = nil
                if pausedDuration > 2.5, let url = self.currentURL {
                    self.startStreamOnQueue(url: url, headers: self.currentHeaders, preserveDisplayedImage: true)
                    return
                }
                self.resumeActiveTaskIfNeeded()
                if self.started && !self.syncController.isRebuffering {
                    let now = CACurrentMediaTime()
                    self.playbackResumedAt = now
                    self.lastVideoPacketArrivalAt = now
                    self.synchronizer.rate = 1.0
                    self.feedRenderers()
                    self.startSyncTimerIfNeeded()
                }
            }
        }
    }

    func setVolume(_ newVolume: Float) {
        let clamped = max(0, min(1, newVolume))
        demuxQueue.async { [weak self] in
            guard let self else { return }
            self.volume = clamped
            self.audioRenderer.volume = clamped
            self.audioRenderer.isMuted = clamped <= 0.0001
        }
    }

    func jumpToLiveEdge() {
        demuxQueue.async { [weak self] in
            guard let self, let url = self.currentURL else { return }
            let buffered = self.totalLiveBufferedSeconds()
            if self.started && buffered > 0.90 {
                self.snapRequested = true
                self.snapRequestedAt = CACurrentMediaTime()
                self.tryPerformPreBufferedSnap(now: self.snapRequestedAt)
            } else {
                self.startStreamOnQueue(url: url, headers: self.currentHeaders, preserveDisplayedImage: true)
            }
        }
    }

    /// Opens a standby connection while keeping the current picture playing
    /// uninterrupted, splicing over cleanly on the standby's first keyframe.
    func seamlessSwitch(url: URL, headers: [String: String], completion: ((Bool) -> Void)? = nil) {
        demuxQueue.async { [weak self] in
            guard let self else {
                completion?(false)
                return
            }
            guard self.started, !self.paused else {
                completion?(false)
                return
            }
            self.cancelStandbyOnQueue(invokeCompletionWith: false)
            self.standbyGeneration &+= 1
            let gen = self.standbyGeneration
            self.standbyBuffer.reset()
            self.standbyHeaderParsed = false
            self.standbyVideoConfigData = nil
            self.standbyVideoFormat = nil
            self.standbyVideoCodec = nil
            self.standbyAudioConfigData = nil
            self.standbyAudioFormat = nil
            self.standbySwitchCompletion = completion

            var request = URLRequest(url: url)
            request.cachePolicy = .reloadIgnoringLocalCacheData
            request.timeoutInterval = 12
            headers.forEach { request.setValue($0.value, forHTTPHeaderField: $0.key) }

            let task = self.ensureURLSession().dataTask(with: request)
            self.standbyTask = task
            self.currentURL = url
            self.currentHeaders = headers
            task.resume()

            let timeout = DispatchWorkItem { [weak self] in
                guard let self, self.standbyGeneration == gen else { return }
                self.cancelStandbyOnQueue(invokeCompletionWith: false)
            }
            self.standbyTimeoutWork = timeout
            self.demuxQueue.asyncAfter(deadline: .now() + 8.0, execute: timeout)
        }
    }

    /// Computes a real-time snapshot ONLY when requested by the Diagnostics HUD.
    func snapshotMetrics() async -> PlaybackMetricsSnapshot {
        let perf: (dropped: Int, total: Int)
        if #available(macOS 14.4, *) {
            let m = await videoRenderer.videoPerformanceMetrics
            perf = (m?.numberOfDroppedFrames ?? 0, m?.totalNumberOfFrames ?? 0)
        } else {
            perf = (0, 0)
        }
        return await withCheckedContinuation { continuation in
            demuxQueue.async { [weak self] in
                guard let self else {
                    continuation.resume(returning: PlaybackMetricsSnapshot())
                    return
                }
                let buffered = self.totalLiveBufferedSeconds()
                let snapshot = PlaybackMetricsSnapshot(
                    codecLabel: self.codecName,
                    formatLabel: "FLV",
                    width: Int(self.videoDimensions.width),
                    height: Int(self.videoDimensions.height),
                    fps: self.measuredFPS,
                    bitrateKbps: self.measuredBitrateKbps,
                    bufferSeconds: buffered,
                    targetBufferSeconds: max(self.syncController.effectiveTarget, self.syncController.requiredFloor),
                    reorderDelayMs: Int(self.maxObservedCTSMs),
                    playbackRate: self.synchronizer.rate,
                    droppedFrames: perf.dropped,
                    totalFrames: perf.total,
                    firstFrameMs: self.firstFrameMs,
                    isHardwareDecoded: true,
                    isCatchingUp: self.syncController.isRebuffering
                )
                continuation.resume(returning: snapshot)
            }
        }
    }

    // MARK: - Stream lifecycle on demuxQueue

    private func ensureURLSession() -> URLSession {
        if let existing = urlSession {
            return existing
        }
        let config = URLSessionConfiguration.ephemeral
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 0
        config.httpMaximumConnectionsPerHost = 4
        let session = URLSession(configuration: config, delegate: sessionDelegate, delegateQueue: delegateQueue)
        urlSession = session
        return session
    }

    private func startStreamOnQueue(url: URL, headers: [String: String], preserveDisplayedImage: Bool) {
        stopOnQueue(removeDisplayedImage: !preserveDisplayedImage)

        activeGeneration &+= 1
        currentURL = url
        currentHeaders = headers
        started = false
        paused = false
        pausedAt = nil
        waitingForKeyframe = true
        snapRequested = false
        snapRequestedAt = 0
        streamHealthyReported = false
        lastReportedBuffering = false
        lastAudioReadyReported = false

        videoFormat = nil
        lastVideoConfigData = nil
        videoCodec = nil
        videoDimensions = CMVideoDimensions(width: 0, height: 0)
        audioFormat = nil
        lastAudioConfigData = nil
        audioClock.reset()
        updateSharedState(codecName: "正在连接 · VideoToolbox", audioReady: false, audioSampleRate: 0)
        lastVideoDTSMs = nil
        latestVideoDTSMs = nil
        latestVideoPTSMs = nil
        maxObservedCTSMs = 0
        minObservedCTSMs = 0
        lastKeyframeDTSMs = nil
        lastVideoPacketArrivalAt = nil
        playbackResumedAt = 0
        chunkParsedVideoFrame = false

        flvBuffer.reset()
        flvHeaderParsed = false
        timestampNormalizer.reset()
        primingBuffer.reset()
        videoQueue.reset()
        audioQueue.reset()

        let now = CACurrentMediaTime()
        syncController.reset(now: now)
        playStartedAt = now
        firstFrameMs = nil
        fpsWindowStart = now
        fpsWindowFrames = 0
        measuredFPS = 0
        bitrateWindowStart = now
        bitrateWindowBytes = 0
        measuredBitrateKbps = 0

        audioRenderer.volume = volume
        audioRenderer.isMuted = volume <= 0.0001

        let session = ensureURLSession()

        var request = URLRequest(url: url)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        headers.forEach { request.setValue($0.value, forHTTPHeaderField: $0.key) }

        let task = session.dataTask(with: request)
        activeTask = task
        startPrimingTimer()
        task.resume()
    }

    private func stopOnQueue(removeDisplayedImage: Bool) {
        activeGeneration &+= 1
        cancelPrimingTimer()
        cancelFeedTimer()
        cancelSyncTimer()
        cancelStandbyOnQueue(invokeCompletionWith: false)
        stopWaitingForVideoReady()
        resumeActiveTaskIfNeeded()
        activeTask?.cancel()
        activeTask = nil

        synchronizer.rate = 0
        videoRenderer.stopRequestingMediaData()
        audioRenderer.stopRequestingMediaData()
        videoRenderer.flush(removingDisplayedImage: removeDisplayedImage)
        audioRenderer.flush()
        audioClock.reset()
        flvBuffer.reset()
        primingBuffer.reset()
        videoQueue.reset()
        audioQueue.reset()

        started = false
        paused = false
        pausedAt = nil
        waitingForKeyframe = true
        snapRequested = false
        lastVideoDTSMs = nil
        latestVideoDTSMs = nil
        latestVideoPTSMs = nil
        maxObservedCTSMs = 0
        minObservedCTSMs = 0
        lastKeyframeDTSMs = nil
        lastVideoPacketArrivalAt = nil
        playbackResumedAt = 0
        chunkParsedVideoFrame = false
        publishBuffering(false)
    }

    private func stopSynchronously() {
        cancelPrimingTimer()
        cancelFeedTimer()
        cancelSyncTimer()
        standbyTimeoutWork?.cancel()
        standbyTimeoutWork = nil
        standbyTask?.cancel()
        standbyTask = nil
        activeTask?.cancel()
        activeTask = nil
        urlSession?.invalidateAndCancel()
        urlSession = nil
        synchronizer.rate = 0
        videoRenderer.stopRequestingMediaData()
        audioRenderer.stopRequestingMediaData()
    }

    private func cancelStandbyOnQueue(invokeCompletionWith result: Bool?) {
        standbyTimeoutWork?.cancel()
        standbyTimeoutWork = nil
        standbyTask?.cancel()
        standbyTask = nil
        standbyBuffer.reset()
        standbyHeaderParsed = false
        standbyVideoConfigData = nil
        standbyVideoFormat = nil
        standbyVideoCodec = nil
        standbyAudioConfigData = nil
        standbyAudioFormat = nil
        let cb = standbySwitchCompletion
        standbySwitchCompletion = nil
        if let result, let cb {
            DispatchQueue.main.async { cb(result) }
        }
    }

    // MARK: - URLSessionDataDelegate handlers (called via WeakFLVSessionDelegate on demuxQueue)

    fileprivate func handleURLSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        let isPrimary = dataTask === activeTask
        let isStandby = dataTask === standbyTask
        guard isPrimary || isStandby else {
            completionHandler(.cancel)
            return
        }
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            if isPrimary {
                failOnMain("直播流打开失败（HTTP \(http.statusCode)）")
            } else {
                cancelStandbyOnQueue(invokeCompletionWith: false)
            }
            completionHandler(.cancel)
            return
        }
        completionHandler(.allow)
    }

    fileprivate func handleURLSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        if dataTask === activeTask {
            recordIncomingBytes(data.count)
            processPrimaryChunk(data)
        } else if dataTask === standbyTask {
            processStandbyChunk(data)
        }
    }

    fileprivate func handleURLSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if task === standbyTask {
            cancelStandbyOnQueue(invokeCompletionWith: false)
            return
        }
        guard task === activeTask else { return }
        activeTask = nil
        cancelPrimingTimer()

        if let error, (error as NSError).code == NSURLErrorCancelled {
            return
        }
        if let error {
            failOnMain(error.localizedDescription)
        } else {
            failOnMain("直播流已结束")
        }
    }

    // MARK: - Primary Demux

    private func processPrimaryChunk(_ chunk: Data) {
        flvBuffer.append(chunk)
        let now = CACurrentMediaTime()
        let preChunkRawSafe = (started && !paused) ? rawSafeLiveBufferedSeconds() : nil
        let preChunkLastVideoAt = lastVideoPacketArrivalAt
        chunkParsedVideoFrame = false
        do {
            if !flvHeaderParsed {
                guard try flvBuffer.popFLVHeader() else { return }
                flvHeaderParsed = true
            }
            while try flvBuffer.popNextTag({ type, timestamp, payload in
                try handlePrimaryTag(type: type, timestamp: timestamp, payload: payload)
            }) != nil {}
            if chunkParsedVideoFrame {
                if started && !paused && now - playbackResumedAt >= 0.40 {
                    if let prevAt = preChunkLastVideoAt {
                        syncController.recordStreamMetrics(
                            maxCTSSec: Double(maxObservedCTSMs) / 1000.0,
                            burstGapSec: now - prevAt,
                            now: now
                        )
                    }
                    if let preRaw = preChunkRawSafe, !syncController.isRebuffering {
                        if syncController.recordPreChunkTrough(safeBufferedSeconds: preRaw, now: now) == .rebufferingPause {
                            synchronizer.rate = 0
                            publishBuffering(true)
                        }
                    }
                }
                lastVideoPacketArrivalAt = now
            }
            if !started {
                evaluatePrimingRelease(now: now)
            } else if !paused {
                feedRenderers()
                evaluateLiveSync(now: now)
            }
        } catch {
            stopOnQueue(removeDisplayedImage: false)
            failOnMain(error.localizedDescription)
        }
    }

    private func handlePrimaryTag(type: UInt8, timestamp: UInt32, payload: Data) throws {
        switch type {
        case 9:
            try handlePrimaryVideo(timestamp: timestamp, payload: payload)
        case 8:
            try handlePrimaryAudio(timestamp: timestamp, payload: payload)
        default:
            break
        }
    }

    private func handlePrimaryVideo(timestamp: UInt32, payload: Data) throws {
        guard let packet = FLVPacketParser.parseVideo(payload) else { return }
        switch packet {
        case .config(let codec, let configData):
            // Skip recreating CMVideoFormatDescription for identical sequence headers
            // repeated before every GOP — prevents VideoToolbox decoder rebuild hitches.
            if configData == lastVideoConfigData, videoFormat != nil, videoCodec == codec {
                return
            }
            let format: CMVideoFormatDescription
            switch codec {
            case .h264: format = try FLVFormatBuilder.avcFormat(configData)
            case .hevc: format = try FLVFormatBuilder.hevcFormat(configData)
            case .av1: format = try FLVFormatBuilder.av1Format(configData)
            }
            lastVideoConfigData = configData
            videoFormat = format
            videoCodec = codec
            videoDimensions = CMVideoFormatDescriptionGetDimensions(format)
            let label = "\(codec.rawValue) · VideoToolbox"
            updateSharedState(codecName: label, audioReady: nil, audioSampleRate: nil)
            publishStatus(label)

        case .codedFrame(_, let isKeyframe, let ctsMs, let body):
            guard let format = videoFormat else { return }
            let dtsMs = timestampNormalizer.normalizeVideo(timestamp)
            let ptsMs = dtsMs + ctsMs
            let clampedCTS = min(max(ctsMs, -2_000), 2_000)
            chunkParsedVideoFrame = true
            maxObservedCTSMs = max(maxObservedCTSMs, clampedCTS)
            minObservedCTSMs = min(minObservedCTSMs, clampedCTS)
            let item = BufferedMediaPacket(
                isVideo: true,
                dtsMs: dtsMs,
                ptsMs: ptsMs,
                keyframe: isKeyframe,
                data: body,
                videoFormat: format,
                audioFormat: nil
            )
            if !started {
                primingBuffer.append(
                    packet: item,
                    dtsMs: dtsMs,
                    ptsMs: ptsMs,
                    isVideo: true,
                    isKeyframe: isKeyframe,
                    now: CACurrentMediaTime(),
                    config: syncController.config
                )
            } else {
                videoQueue.append(item)
                latestVideoDTSMs = max(latestVideoDTSMs ?? dtsMs, dtsMs)
                latestVideoPTSMs = max(latestVideoPTSMs ?? ptsMs, ptsMs)
                if isKeyframe {
                    if let prevKFDTS = lastKeyframeDTSMs, dtsMs > prevKFDTS {
                        syncController.recordStreamMetrics(
                            maxCTSSec: Double(maxObservedCTSMs) / 1000.0,
                            gopSeconds: Double(dtsMs - prevKFDTS) / 1000.0,
                            now: CACurrentMediaTime()
                        )
                    }
                    lastKeyframeDTSMs = dtsMs
                }
                if videoQueue.count > emergencyVideoQueueCap {
                    suspendActiveTaskIfNeeded()
                }
            }
        }
    }

    private func handlePrimaryAudio(timestamp: UInt32, payload: Data) throws {
        guard let packet = FLVPacketParser.parseAudio(payload) else { return }
        switch packet {
        case .aacConfig(let configData):
            if configData == lastAudioConfigData, audioFormat != nil {
                return
            }
            let config = try AACAudioConfig.parse(configData)
            let format = try makeAACFormat(config)
            lastAudioConfigData = configData
            audioFormat = format
            audioClock = AACSampleClock(sampleRate: Int32(config.sampleRate), framesPerPacket: Int32(config.framesPerPacket))
            let ready = audioRenderer.status != .failed
            lastAudioReadyReported = ready
            updateSharedState(codecName: nil, audioReady: ready, audioSampleRate: config.sampleRate)

        case .aacFrame(let body):
            guard let format = audioFormat else { return }
            // Never allow an audio packet to corrupt video's timestamp offset.
            let ptsMs = timestampNormalizer.normalizeAudio(timestamp)
            let item = BufferedMediaPacket(
                isVideo: false,
                dtsMs: ptsMs,
                ptsMs: ptsMs,
                keyframe: true,
                data: body,
                videoFormat: nil,
                audioFormat: format
            )
            if !started {
                primingBuffer.append(
                    packet: item,
                    dtsMs: ptsMs,
                    ptsMs: ptsMs,
                    isVideo: false,
                    isKeyframe: false,
                    now: CACurrentMediaTime(),
                    config: syncController.config
                )
            } else {
                audioQueue.append(item)
            }
        }
    }

    // MARK: - Startup Priming

    private func startPrimingTimer() {
        cancelPrimingTimer()
        let timer = DispatchSource.makeTimerSource(queue: demuxQueue)
        timer.schedule(deadline: .now() + 0.06, repeating: 0.09, leeway: .milliseconds(20))
        timer.setEventHandler { [weak self] in
            guard let self, !self.started else { return }
            self.evaluatePrimingRelease(now: CACurrentMediaTime())
        }
        primingTimer = timer
        timer.resume()
    }

    private func cancelPrimingTimer() {
        primingTimer?.cancel()
        primingTimer = nil
    }

    private func evaluatePrimingRelease(now: TimeInterval) {
        guard !started, primingBuffer.shouldRelease(now: now, config: syncController.config) else {
            return
        }
        cancelPrimingTimer()
        let drained = primingBuffer.drain(config: syncController.config)
        guard let firstVideo = drained.entries.first(where: { $0.isVideo && $0.isKeyframe }) else {
            startPrimingTimer()
            return
        }

        maxObservedCTSMs = max(maxObservedCTSMs, drained.maxCTSMs)
        minObservedCTSMs = min(minObservedCTSMs, drained.minCTSMs)
        syncController.recordStreamMetrics(
            maxCTSSec: Double(maxObservedCTSMs) / 1000.0,
            gopSeconds: drained.observedGOPSeconds,
            now: now
        )

        // Move drained packets into the paced queues instead of flooding the renderer.
        videoQueue.reset()
        audioQueue.reset()
        latestVideoDTSMs = firstVideo.dtsMs
        latestVideoPTSMs = firstVideo.ptsMs
        lastKeyframeDTSMs = firstVideo.dtsMs
        for entry in drained.entries {
            if entry.isVideo {
                videoQueue.append(entry.packet)
                latestVideoDTSMs = max(latestVideoDTSMs ?? entry.dtsMs, entry.dtsMs)
                latestVideoPTSMs = max(latestVideoPTSMs ?? entry.ptsMs, entry.ptsMs)
                if entry.isKeyframe {
                    lastKeyframeDTSMs = max(lastKeyframeDTSMs ?? entry.dtsMs, entry.dtsMs)
                }
            } else {
                audioQueue.append(entry.packet)
            }
        }

        audioQueue.dropWhile { $0.ptsMs < firstVideo.ptsMs - 40 }
        waitingForKeyframe = false
        let startTime = CMTime(value: firstVideo.ptsMs, timescale: 1_000)
        // Seed initial bounded lead right into the renderers so frame 1 and B-frames decode cleanly.
        enqueueBoundedInitialLead(anchorPTSMs: firstVideo.ptsMs)

        started = true
        playbackResumedAt = now
        lastVideoPacketArrivalAt = now
        synchronizer.setRate(paused ? 0 : 1.0, time: startTime)
        publishBuffering(false)
        scheduleFirstFrameCheck(generation: activeGeneration, remainingAttempts: 6)
        startSyncTimerIfNeeded()

        if !videoQueue.isEmpty || !audioQueue.isEmpty {
            startFeedTimerIfNeeded()
        }

        if !streamHealthyReported {
            streamHealthyReported = true
            DispatchQueue.main.async { [weak self] in
                self?.onStreamHealthy?()
            }
        }
    }

    private func enqueueBoundedInitialLead(anchorPTSMs: Int64) {
        let videoLimitMs = anchorPTSMs + effectiveVideoRendererLeadMs
        while let next = videoQueue.peek(), next.dtsMs <= videoLimitMs {
            guard videoRenderer.isReadyForMoreMediaData else { break }
            _ = videoQueue.pop()
            enqueueVideoPacket(next)
        }
        let audioLimitMs = anchorPTSMs + effectiveAudioRendererLeadMs
        while let next = audioQueue.peek(), next.ptsMs <= audioLimitMs {
            guard audioRenderer.isReadyForMoreMediaData else { break }
            _ = audioQueue.pop()
            enqueueAudioPacket(next)
        }
    }

    // MARK: - Paced Renderer Feeding

    private func feedRenderers() {
        guard started, !paused else { return }
        let now = CACurrentMediaTime()

        if snapRequested {
            if tryPerformPreBufferedSnap(now: now) {
                return
            }
            if now - snapRequestedAt > 6.0 {
                snapRequested = false
                syncController.cancelSnap()
            }
        }

        let currentSeconds = CMTimeGetSeconds(synchronizer.currentTime())
        let currentMs: Int64 = currentSeconds.isFinite ? Int64(currentSeconds * 1000.0) : (lastVideoDTSMs ?? 0)
        let videoLimitMs = currentMs + effectiveVideoRendererLeadMs
        let audioLimitMs = currentMs + effectiveAudioRendererLeadMs

        while let next = videoQueue.peek(), next.dtsMs <= videoLimitMs {
            if !videoRenderer.isReadyForMoreMediaData {
                beginWaitingForVideoReady()
                break
            }
            _ = videoQueue.pop()
            enqueueVideoPacket(next)
        }

        while let next = audioQueue.peek(), next.ptsMs <= audioLimitMs {
            guard audioRenderer.isReadyForMoreMediaData else { break }
            _ = audioQueue.pop()
            enqueueAudioPacket(next)
        }

        if videoQueue.count < emergencyVideoQueueCap / 2 {
            resumeActiveTaskIfNeeded()
        }

        if !videoQueue.isEmpty || !audioQueue.isEmpty {
            startFeedTimerIfNeeded()
        } else {
            cancelFeedTimer()
        }
    }

    private func startFeedTimerIfNeeded() {
        guard feedTimer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: demuxQueue)
        timer.schedule(deadline: .now() + 0.04, repeating: 0.08, leeway: .milliseconds(20))
        timer.setEventHandler { [weak self] in
            guard let self, self.started, !self.paused else {
                self?.cancelFeedTimer()
                return
            }
            self.feedRenderers()
        }
        feedTimer = timer
        timer.resume()
    }

    private func cancelFeedTimer() {
        feedTimer?.cancel()
        feedTimer = nil
    }

    private func startSyncTimerIfNeeded() {
        guard syncTimer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: demuxQueue)
        timer.schedule(deadline: .now() + 0.50, repeating: 0.50, leeway: .milliseconds(100))
        timer.setEventHandler { [weak self] in
            guard let self, self.started, !self.paused else {
                self?.cancelSyncTimer()
                return
            }
            self.evaluateLiveSync(now: CACurrentMediaTime())
        }
        syncTimer = timer
        timer.resume()
    }

    private func cancelSyncTimer() {
        syncTimer?.cancel()
        syncTimer = nil
    }

    /// Finds the latest keyframe in `videoQueue` that already has enough safe DTS
    /// trailing video buffered behind it, and atomically snaps straight there.
    @discardableResult
    private func tryPerformPreBufferedSnap(now: TimeInterval) -> Bool {
        guard let latestDTS = latestVideoDTSMs else { return false }
        let safeFrontierMs = latestDTS + min(0, minObservedCTSMs)
        let minTrailMs = Int64((max(syncController.effectiveTarget, syncController.requiredFloor) * 1000.0).rounded())
        guard let kfIndex = videoQueue.lastIndex(where: { $0.keyframe && (safeFrontierMs - $0.ptsMs) >= minTrailMs }) else {
            return false
        }
        let kf = videoQueue.element(at: kfIndex)
        let currentSeconds = CMTimeGetSeconds(synchronizer.currentTime())
        if currentSeconds.isFinite {
            let currentMs = Int64(currentSeconds * 1000.0)
            guard kf.ptsMs - currentMs >= 1_200 else {
                return false
            }
        }
        videoQueue.dropBefore(index: kfIndex)
        audioQueue.dropWhile { $0.ptsMs < kf.ptsMs - 30 }

        videoRenderer.flush(removingDisplayedImage: false)
        audioRenderer.flush()
        audioClock.reset()
        lastVideoDTSMs = nil
        waitingForKeyframe = false

        enqueueBoundedInitialLead(anchorPTSMs: kf.ptsMs)
        synchronizer.setRate(paused ? 0 : 1.0, time: CMTime(value: kf.ptsMs, timescale: 1_000))
        lastKeyframeDTSMs = kf.dtsMs
        playbackResumedAt = now
        lastVideoPacketArrivalAt = now
        snapRequested = false
        syncController.acknowledgeSnap(now: now)
        publishBuffering(false)
        return true
    }

    private func enqueueVideoPacket(_ packet: BufferedMediaPacket) {
        guard let format = packet.videoFormat else { return }
        if videoRenderer.requiresFlushToResumeDecoding || videoRenderer.status == .failed {
            videoRenderer.flush(removingDisplayedImage: false)
            waitingForKeyframe = true
        }
        if waitingForKeyframe {
            guard packet.keyframe else { return }
            waitingForKeyframe = false
        }
        lastVideoDTSMs = packet.dtsMs
        guard let sample = try? makeVideoSample(packet.data, format: format, ptsMs: packet.ptsMs, dtsMs: packet.dtsMs, keyframe: packet.keyframe) else {
            return
        }
        videoRenderer.enqueue(sample)
        recordRenderedFrame()
    }

    private func enqueueAudioPacket(_ packet: BufferedMediaPacket) {
        guard let format = packet.audioFormat else { return }
        if audioRenderer.status == .failed {
            audioRenderer.flush()
            audioClock.reset()
        }
        let containerPTS = CMTime(value: packet.ptsMs, timescale: 1_000)
        let pts = audioClock.presentationTime(containerPTS: containerPTS)
        let duration = CMTime(value: CMTimeValue(audioClock.framesPerPacket), timescale: CMTimeScale(audioClock.sampleRate))
        guard let sample = try? makeAudioSample(packet.data, format: format, pts: pts, duration: duration) else {
            return
        }
        audioRenderer.enqueue(sample)
        audioClock.advance()
        let ready = audioRenderer.status != .failed
        if ready != lastAudioReadyReported {
            lastAudioReadyReported = ready
            updateSharedState(codecName: nil, audioReady: ready, audioSampleRate: nil)
        }
    }

    private func evaluateLiveSync(now: TimeInterval) {
        guard started, !paused else { return }
        let buffered = totalLiveBufferedSeconds()
        let action = syncController.evaluate(bufferedSeconds: buffered, now: now)
        switch action {
        case .keep:
            break
        case .resume:
            feedRenderers()
            playbackResumedAt = now
            lastVideoPacketArrivalAt = now
            synchronizer.rate = 1.0
            publishBuffering(false)
        case .rebufferingPause:
            synchronizer.rate = 0
            publishBuffering(true)
        case .beginLiveSnap:
            snapRequested = true
            snapRequestedAt = now
            tryPerformPreBufferedSnap(now: now)
        }
    }

    private func rawSafeLiveBufferedSeconds() -> Double {
        guard started, let latestDTSMs = latestVideoDTSMs else {
            return primingBuffer.bufferedVideoSeconds
        }
        let currentSeconds = CMTimeGetSeconds(synchronizer.currentTime())
        guard currentSeconds.isFinite else { return 0 }
        let safeFrontierMs = latestDTSMs + min(0, minObservedCTSMs)
        return (Double(safeFrontierMs) / 1000.0) - currentSeconds
    }

    private func totalLiveBufferedSeconds() -> Double {
        max(0, rawSafeLiveBufferedSeconds())
    }

    // MARK: - Backpressure (only emergency cap or renderer-ready wakeup)

    private func suspendActiveTaskIfNeeded() {
        guard !isTaskSuspended, let task = activeTask else { return }
        isTaskSuspended = true
        task.suspend()
    }

    private func resumeActiveTaskIfNeeded() {
        guard isTaskSuspended else { return }
        isTaskSuspended = false
        activeTask?.resume()
    }

    private func beginWaitingForVideoReady() {
        guard !isRequestingVideoReady else { return }
        isRequestingVideoReady = true
        videoRenderer.requestMediaDataWhenReady(on: demuxQueue) { [weak self] in
            guard let self else { return }
            self.stopWaitingForVideoReady()
            self.feedRenderers()
        }
    }

    private func stopWaitingForVideoReady() {
        guard isRequestingVideoReady else { return }
        isRequestingVideoReady = false
        videoRenderer.stopRequestingMediaData()
    }

    // MARK: - Seamless standby splice

    private func processStandbyChunk(_ chunk: Data) {
        standbyBuffer.append(chunk)
        do {
            if !standbyHeaderParsed {
                guard try standbyBuffer.popFLVHeader() else { return }
                standbyHeaderParsed = true
            }
            while let matched = try standbyBuffer.popNextTag({ type, timestamp, payload in
                try handleStandbyTag(type: type, timestamp: timestamp, payload: payload)
            }) {
                if matched {
                    return
                }
            }
        } catch {
            cancelStandbyOnQueue(invokeCompletionWith: false)
        }
    }

    private func handleStandbyTag(type: UInt8, timestamp: UInt32, payload: Data) throws -> Bool {
        switch type {
        case 8:
            if case .aacConfig(let data) = FLVPacketParser.parseAudio(payload) {
                let config = try AACAudioConfig.parse(data)
                standbyAudioConfigData = data
                standbyAudioFormat = try makeAACFormat(config)
            }
            return false

        case 9:
            guard let packet = FLVPacketParser.parseVideo(payload) else { return false }
            switch packet {
            case .config(let codec, let configData):
                if configData == lastVideoConfigData, let existing = videoFormat, videoCodec == codec {
                    standbyVideoConfigData = configData
                    standbyVideoFormat = existing
                    standbyVideoCodec = codec
                    return false
                }
                switch codec {
                case .h264: standbyVideoFormat = try FLVFormatBuilder.avcFormat(configData)
                case .hevc: standbyVideoFormat = try FLVFormatBuilder.hevcFormat(configData)
                case .av1: standbyVideoFormat = try FLVFormatBuilder.av1Format(configData)
                }
                standbyVideoConfigData = configData
                standbyVideoCodec = codec
                return false

            case .codedFrame(_, let isKeyframe, let ctsMs, let body):
                guard isKeyframe, let newVideoFormat = standbyVideoFormat else { return false }
                promoteStandby(
                    keyframeTimestamp: timestamp,
                    ctsMs: ctsMs,
                    payload: body,
                    newVideoFormat: newVideoFormat
                )
                return true
            }

        default:
            return false
        }
    }

    private func promoteStandby(
        keyframeTimestamp: UInt32,
        ctsMs: Int64,
        payload: Data,
        newVideoFormat: CMVideoFormatDescription
    ) {
        standbyTimeoutWork?.cancel()
        standbyTimeoutWork = nil
        let completion = standbySwitchCompletion
        standbySwitchCompletion = nil

        let anchorMs = max(latestVideoDTSMs ?? 0, latestVideoPTSMs ?? 0, lastVideoDTSMs ?? 0) + 16

        let oldTask = activeTask
        resumeActiveTaskIfNeeded()
        oldTask?.cancel()

        activeTask = standbyTask
        standbyTask = nil
        flvBuffer = standbyBuffer
        standbyBuffer.reset()
        flvHeaderParsed = true
        standbyHeaderParsed = false

        if let data = standbyVideoConfigData { lastVideoConfigData = data }
        videoFormat = newVideoFormat
        videoDimensions = CMVideoFormatDescriptionGetDimensions(newVideoFormat)
        if let codec = standbyVideoCodec {
            videoCodec = codec
            let label = "\(codec.rawValue) · VideoToolbox"
            updateSharedState(codecName: label, audioReady: nil, audioSampleRate: nil)
            publishStatus(label)
        }
        if let newAudioFormat = standbyAudioFormat, let rawConfig = standbyAudioConfigData,
           rawConfig != lastAudioConfigData,
           let parsed = try? AACAudioConfig.parse(rawConfig) {
            lastAudioConfigData = rawConfig
            audioFormat = newAudioFormat
            audioClock = AACSampleClock(sampleRate: Int32(parsed.sampleRate), framesPerPacket: Int32(parsed.framesPerPacket))
            let ready = audioRenderer.status != .failed
            lastAudioReadyReported = ready
            updateSharedState(codecName: nil, audioReady: ready, audioSampleRate: parsed.sampleRate)
        }

        standbyVideoConfigData = nil
        standbyVideoFormat = nil
        standbyVideoCodec = nil
        standbyAudioConfigData = nil
        standbyAudioFormat = nil

        timestampNormalizer.beginSplice(nextAnchorMs: anchorMs)
        let dtsMs = timestampNormalizer.normalizeVideo(keyframeTimestamp)
        let ptsMs = dtsMs + ctsMs
        let kfPacket = BufferedMediaPacket(
            isVideo: true,
            dtsMs: dtsMs,
            ptsMs: ptsMs,
            keyframe: true,
            data: payload,
            videoFormat: newVideoFormat,
            audioFormat: nil
        )
        videoQueue.append(kfPacket)
        latestVideoDTSMs = max(latestVideoDTSMs ?? dtsMs, dtsMs)
        latestVideoPTSMs = max(latestVideoPTSMs ?? ptsMs, ptsMs)
        lastKeyframeDTSMs = dtsMs
        let now = CACurrentMediaTime()
        playbackResumedAt = now
        lastVideoPacketArrivalAt = now

        while flvBuffer.popNextTag({ type, timestamp, payload in
            try? handlePrimaryTag(type: type, timestamp: timestamp, payload: payload)
        }) != nil {}
        feedRenderers()

        if let completion {
            DispatchQueue.main.async { completion(true) }
        }
    }

    // MARK: - Observers

    private func installRendererObservers() {
        audioFlushObserver = NotificationCenter.default.addObserver(
            forName: .AVSampleBufferAudioRendererWasFlushedAutomatically,
            object: audioRenderer,
            queue: nil
        ) { [weak self] _ in
            self?.demuxQueue.async {
                self?.audioClock.reset()
            }
        }

        videoFlushObserver = NotificationCenter.default.addObserver(
            forName: AVSampleBufferVideoRenderer.requiresFlushToResumeDecodingDidChangeNotification,
            object: videoRenderer,
            queue: nil
        ) { [weak self] _ in
            self?.demuxQueue.async {
                guard let self, self.videoRenderer.requiresFlushToResumeDecoding else { return }
                self.videoRenderer.flush(removingDisplayedImage: false)
                self.waitingForKeyframe = true
            }
        }

        decodeFailureObserver = NotificationCenter.default.addObserver(
            forName: AVSampleBufferVideoRenderer.didFailToDecodeNotification,
            object: videoRenderer,
            queue: nil
        ) { [weak self] _ in
            self?.demuxQueue.async {
                guard let self else { return }
                self.videoRenderer.flush(removingDisplayedImage: false)
                self.waitingForKeyframe = true
            }
        }
    }

    // MARK: - Telemetry helpers (zero disk I/O)

    private func recordIncomingBytes(_ count: Int) {
        let now = CACurrentMediaTime()
        bitrateWindowBytes += count
        let elapsed = now - bitrateWindowStart
        if elapsed >= 1.0 {
            measuredBitrateKbps = (Double(bitrateWindowBytes) * 8.0 / 1000.0) / elapsed
            bitrateWindowBytes = 0
            bitrateWindowStart = now
        }
    }

    private func recordRenderedFrame() {
        let now = CACurrentMediaTime()
        fpsWindowFrames += 1
        let elapsed = now - fpsWindowStart
        if elapsed >= 1.0 {
            measuredFPS = Double(fpsWindowFrames) / elapsed
            fpsWindowFrames = 0
            fpsWindowStart = now
        }
    }

    private func scheduleFirstFrameCheck(generation: UInt64, remainingAttempts: Int) {
        guard remainingAttempts > 0, #available(macOS 14.4, *) else { return }
        demuxQueue.asyncAfter(deadline: .now() + 0.14) { [weak self] in
            guard let self, self.activeGeneration == generation, self.firstFrameMs == nil else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                if self.displayLayer.isReadyForDisplay {
                    let ms = Int(((CACurrentMediaTime() - self.playStartedAt) * 1000).rounded())
                    self.demuxQueue.async {
                        if self.activeGeneration == generation, self.firstFrameMs == nil {
                            self.firstFrameMs = ms
                        }
                    }
                } else {
                    self.demuxQueue.async {
                        guard self.activeGeneration == generation else { return }
                        self.scheduleFirstFrameCheck(generation: generation, remainingAttempts: remainingAttempts - 1)
                    }
                }
            }
        }
    }

    private func updateSharedState(codecName: String?, audioReady: Bool?, audioSampleRate: Int?) {
        stateLock.lock()
        if let codecName { _codecName = codecName }
        if let audioReady { _audioReady = audioReady }
        if let audioSampleRate { _audioSampleRate = audioSampleRate }
        stateLock.unlock()
    }

    private func publishStatus(_ text: String) {
        DispatchQueue.main.async { [weak self] in
            self?.onStatus?(text)
        }
    }

    private func publishBuffering(_ value: Bool) {
        guard lastReportedBuffering != value else { return }
        lastReportedBuffering = value
        DispatchQueue.main.async { [weak self] in
            self?.onCatchingUpChanged?(value)
        }
    }

    private func failOnMain(_ message: String) {
        DispatchQueue.main.async { [weak self] in
            self?.onFailure?(message)
        }
    }

    // MARK: - CMSampleBuffer helpers

    private func makeVideoSample(
        _ data: Data,
        format: CMVideoFormatDescription,
        ptsMs: Int64,
        dtsMs: Int64,
        keyframe: Bool
    ) throws -> CMSampleBuffer {
        let pts = CMTime(value: ptsMs, timescale: 1_000)
        let dts = CMTime(value: dtsMs, timescale: 1_000)
        let block = try makeBlockBuffer(data)
        // Use .invalid duration so CoreMedia derives exact presentation cadence
        // from PTS instead of jittery rounded FLV millisecond deltas.
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: pts, decodeTimeStamp: dts)
        var sampleSize = data.count
        var sample: CMSampleBuffer?
        let status = CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault,
            dataBuffer: block,
            formatDescription: format,
            sampleCount: 1,
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
            sampleSizeEntryCount: 1,
            sampleSizeArray: &sampleSize,
            sampleBufferOut: &sample
        )
        guard status == noErr, let sample else { throw SiteError.message("无法创建视频样本") }
        if !keyframe, let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true) {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(
                dict,
                Unmanaged.passUnretained(kCMSampleAttachmentKey_NotSync).toOpaque(),
                Unmanaged.passUnretained(kCFBooleanTrue).toOpaque()
            )
        }
        return sample
    }

    private func makeAudioSample(
        _ data: Data,
        format: CMAudioFormatDescription,
        pts: CMTime,
        duration: CMTime
    ) throws -> CMSampleBuffer {
        let block = try makeBlockBuffer(data)
        var packet = AudioStreamPacketDescription(
            mStartOffset: 0,
            mVariableFramesInPacket: 0,
            mDataByteSize: UInt32(data.count)
        )
        var sample: CMSampleBuffer?
        let status = CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: kCFAllocatorDefault,
            dataBuffer: block,
            formatDescription: format,
            sampleCount: 1,
            presentationTimeStamp: pts,
            packetDescriptions: &packet,
            sampleBufferOut: &sample
        )
        guard status == noErr, let sample else { throw SiteError.message("无法创建音频样本") }
        return sample
    }

    private func makeBlockBuffer(_ data: Data) throws -> CMBlockBuffer {
        let memory = SampleMemory(retaining: data)
        var source = CMBlockBufferCustomBlockSource(
            version: kCMBlockBufferCustomBlockSourceVersion,
            AllocateBlock: nil,
            FreeBlock: { refCon, _, _ in
                guard let refCon else { return }
                Unmanaged<SampleMemory>.fromOpaque(refCon).release()
            },
            refCon: Unmanaged.passRetained(memory).toOpaque()
        )
        var block: CMBlockBuffer?
        let status = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault,
            memoryBlock: memory.pointer,
            blockLength: memory.count,
            blockAllocator: kCFAllocatorNull,
            customBlockSource: &source,
            offsetToData: 0,
            dataLength: memory.count,
            flags: 0,
            blockBufferOut: &block
        )
        guard status == kCMBlockBufferNoErr, let block else {
            Unmanaged<SampleMemory>.fromOpaque(source.refCon!).release()
            throw SiteError.message("无法创建媒体缓冲")
        }
        return block
    }

    private func makeAACFormat(_ config: AACAudioConfig) throws -> CMAudioFormatDescription {
        var asbd = AudioStreamBasicDescription(
            mSampleRate: Float64(config.sampleRate),
            mFormatID: kAudioFormatMPEG4AAC,
            mFormatFlags: 0,
            mBytesPerPacket: 0,
            mFramesPerPacket: UInt32(config.framesPerPacket),
            mBytesPerFrame: 0,
            mChannelsPerFrame: UInt32(max(config.channels, 1)),
            mBitsPerChannel: 0,
            mReserved: 0
        )
        var format: CMAudioFormatDescription?
        let status = config.magicCookie.withUnsafeBytes { raw -> OSStatus in
            CMAudioFormatDescriptionCreate(
                allocator: kCFAllocatorDefault,
                asbd: &asbd,
                layoutSize: 0,
                layout: nil,
                magicCookieSize: config.magicCookie.count,
                magicCookie: raw.baseAddress,
                extensions: nil,
                formatDescriptionOut: &format
            )
        }
        guard status == noErr, let format else { throw SiteError.message("无法创建音频格式") }
        return format
    }
}

/// O(1) cursor-backed queue avoiding repeated front array shifts.
private struct PacketQueue<Element> {
    private var storage: [Element] = []
    private var head = 0

    var count: Int { max(storage.count - head, 0) }
    var isEmpty: Bool { count == 0 }

    mutating func reset() {
        storage.removeAll(keepingCapacity: true)
        head = 0
    }

    mutating func append(_ element: Element) {
        storage.append(element)
    }

    func peek() -> Element? {
        head < storage.count ? storage[head] : nil
    }

    mutating func pop() -> Element? {
        guard head < storage.count else { return nil }
        let element = storage[head]
        head += 1
        compactIfNeeded()
        return element
    }

    func element(at index: Int) -> Element {
        storage[index]
    }

    func lastIndex(where predicate: (Element) -> Bool) -> Int? {
        guard head < storage.count else { return nil }
        var idx = storage.count - 1
        while idx >= head {
            if predicate(storage[idx]) { return idx }
            if idx == head { break }
            idx -= 1
        }
        return nil
    }

    mutating func dropBefore(index: Int) {
        if index > head {
            head = min(index, storage.count)
            compactIfNeeded()
        }
    }

    mutating func dropWhile(_ predicate: (Element) -> Bool) {
        while head < storage.count, predicate(storage[head]) {
            head += 1
        }
        compactIfNeeded()
    }

    private mutating func compactIfNeeded() {
        if head >= storage.count {
            storage.removeAll(keepingCapacity: true)
            head = 0
        } else if head >= 128 && head * 2 >= storage.count {
            storage.removeFirst(head)
            head = 0
        }
    }
}

/// FLV timestamps are whole milliseconds. A 48 kHz AAC frame lasts 21.333 ms,
/// so stamping each packet with the container time leaves a gap or overlap at
/// every boundary. AVSampleBufferAudioRenderer hears that as continuous crackle.
struct AACSampleClock {
    let sampleRate: Int32
    let framesPerPacket: Int32
    private var anchor: CMTime?
    private var packetIndex: Int64 = 0

    init(sampleRate: Int32, framesPerPacket: Int32) {
        self.sampleRate = max(sampleRate, 1)
        self.framesPerPacket = max(framesPerPacket, 1)
    }

    mutating func reset() {
        anchor = nil
        packetIndex = 0
    }

    mutating func presentationTime(containerPTS: CMTime) -> CMTime {
        if let anchor {
            let predicted = CMTimeAdd(
                anchor,
                CMTime(value: packetIndex * Int64(framesPerPacket), timescale: sampleRate)
            )
            let drift = abs(CMTimeGetSeconds(containerPTS) - CMTimeGetSeconds(predicted))
            if drift > 0.12 {
                self.anchor = containerPTS
                packetIndex = 0
                return containerPTS
            }
            return predicted
        }
        anchor = containerPTS
        packetIndex = 0
        return containerPTS
    }

    mutating func advance() {
        packetIndex += 1
    }
}

struct AACAudioConfig {
    var sampleRate: Int
    var channels: Int
    var framesPerPacket: Int
    var magicCookie: Data

    static func parse(_ asc: Data) throws -> AACAudioConfig {
        guard asc.count >= 2 else { throw SiteError.message("AAC 配置无效") }
        var bits = BitReader(asc)
        var objectType = bits.read(5)
        if objectType == 31 {
            objectType = 32 + bits.read(6)
        }
        let frequencyIndex = bits.read(4)
        let sampleRate: Int
        if frequencyIndex == 15 {
            sampleRate = bits.read(24)
        } else {
            let rates = [96000, 88200, 64000, 48000, 44100, 32000, 24000, 22050, 16000, 12000, 11025, 8000, 7350]
            sampleRate = frequencyIndex < rates.count ? rates[frequencyIndex] : 48000
        }
        let channels = bits.read(4)
        var outputRate = sampleRate
        var framesPerPacket = (objectType == 5 || objectType == 29) ? 2048 : 1024
        if objectType != 5 && objectType != 29 {
            let frameLengthFlag = bits.read(1)
            let dependsOnCoreCoder = bits.read(1)
            if dependsOnCoreCoder == 1 {
                _ = bits.read(14)
            }
            let extensionFlag = bits.read(1)
            if frameLengthFlag == 1 {
                framesPerPacket = 960
            }
            if channels == 0 {
                bits.skipProgramConfigElement()
            }
            if extensionFlag == 1, bits.remaining >= 16, bits.peek(11) == 0x2b7 {
                _ = bits.read(11)
                let extensionObjectType = bits.read(5)
                if extensionObjectType == 5, bits.read(1) == 1 {
                    outputRate = bits.readSampleRate()
                    framesPerPacket = 2048
                }
            } else if bits.remaining >= 16, bits.peek(11) == 0x2b7 {
                _ = bits.read(11)
                let extensionObjectType = bits.read(5)
                if extensionObjectType == 5, bits.read(1) == 1 {
                    outputRate = bits.readSampleRate()
                    framesPerPacket = 2048
                }
            }
        }
        guard outputRate > 0 else { throw SiteError.message("AAC 采样率无效") }
        return AACAudioConfig(
            sampleRate: outputRate,
            channels: max(channels, 1),
            framesPerPacket: framesPerPacket,
            magicCookie: asc
        )
    }
}

private struct BitReader {
    private let bytes: [UInt8]
    private var bitOffset = 0

    init(_ data: Data) {
        bytes = Array(data)
    }

    var remaining: Int { max(bytes.count * 8 - bitOffset, 0) }

    mutating func read(_ count: Int) -> Int {
        var value = 0
        for _ in 0..<count {
            value = (value << 1) | readBit()
        }
        return value
    }

    func peek(_ count: Int) -> Int {
        var copy = self
        return copy.read(count)
    }

    mutating func readSampleRate() -> Int {
        let frequencyIndex = read(4)
        if frequencyIndex == 15 {
            return read(24)
        }
        let rates = [96000, 88200, 64000, 48000, 44100, 32000, 24000, 22050, 16000, 12000, 11025, 8000, 7350]
        return frequencyIndex < rates.count ? rates[frequencyIndex] : 0
    }

    mutating func skipProgramConfigElement() {
        _ = read(4)
        _ = read(2)
        _ = read(4)
        let front = read(4)
        let side = read(4)
        let back = read(4)
        let lfe = read(2)
        let assoc = read(3)
        let valid = read(4)
        if read(1) == 1 { _ = read(8) }
        if read(1) == 1 { _ = read(8) }
        if read(1) == 1 { _ = read(3) }
        for _ in 0..<(front + side + back) { _ = read(5) }
        for _ in 0..<lfe { _ = read(4) }
        for _ in 0..<assoc { _ = read(4) }
        for _ in 0..<valid { _ = read(5) }
        alignToByte()
        let comment = read(8)
        for _ in 0..<comment { _ = read(8) }
    }

    private mutating func readBit() -> Int {
        let byteIndex = bitOffset / 8
        let bitIndex = 7 - (bitOffset % 8)
        let bit = byteIndex < bytes.count ? Int((bytes[byteIndex] >> bitIndex) & 1) : 0
        bitOffset += 1
        return bit
    }

    private mutating func alignToByte() {
        let remainder = bitOffset % 8
        if remainder != 0 {
            bitOffset += 8 - remainder
        }
    }
}

private final class SampleMemory {
    let storage: NSData
    let pointer: UnsafeMutableRawPointer
    let count: Int

    init(retaining data: Data) {
        let storage = data as NSData
        self.storage = storage
        count = max(storage.length, 1)
        if storage.length == 0 {
            pointer = UnsafeMutableRawPointer.allocate(byteCount: 1, alignment: 16)
        } else {
            pointer = UnsafeMutableRawPointer(mutating: storage.bytes)
        }
    }

    deinit {
        if storage.length == 0 {
            pointer.deallocate()
        }
    }
}

private final class WeakFLVSessionDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    weak var owner: FLVHardwarePlayer?

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        guard let owner else {
            completionHandler(.cancel)
            return
        }
        owner.handleURLSession(session, dataTask: dataTask, didReceive: response, completionHandler: completionHandler)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        owner?.handleURLSession(session, dataTask: dataTask, didReceive: data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        owner?.handleURLSession(session, task: task, didCompleteWithError: error)
    }
}

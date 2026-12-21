import AVFoundation
import CoreMedia
import Foundation

/// Plays HTTP-FLV with the system decode path. Compressed H.264/HEVC samples
/// are handed to AVSampleBufferDisplayLayer, which uses VideoToolbox.
final class FLVHardwarePlayer: NSObject {
    let displayLayer = AVSampleBufferDisplayLayer()
    private let videoRenderer: AVSampleBufferVideoRenderer
    private let audioRenderer = AVSampleBufferAudioRenderer()
    private let synchronizer = AVSampleBufferRenderSynchronizer()
    private var task: Task<Void, Never>?
    private var metricsTask: Task<Void, Never>?
    private var videoFormat: CMVideoFormatDescription?
    private var audioFormat: CMAudioFormatDescription?
    private var audioClock = AACSampleClock(sampleRate: 48_000, framesPerPacket: 1_024)
    private var started = false
    private var paused = false
    private var volume: Float = 1
    private var lastVideoDTS: CMTime?
    private var videoDuration = CMTime(value: 1, timescale: 60)
    private var waitingForKeyframe = false
    private var playStartedAt: CFAbsoluteTime = 0
    private var firstFrameMs: Int?
    private var lastReceivedVideoTS: Int?
    private var liveEdgeCatchUps = 0
    private(set) var codecName = "VideoToolbox"
    private(set) var audioReady = false
    private(set) var audioSampleRate = 0

    var onStatus: ((String) -> Void)?
    var onFailure: ((String) -> Void)?

    override init() {
        videoRenderer = displayLayer.sampleBufferRenderer
        super.init()
        displayLayer.videoGravity = .resizeAspect
        displayLayer.isOpaque = true
        displayLayer.preventsDisplaySleepDuringVideoPlayback = true
        // Enqueue on the renderer so compressed frames can stay off the main
        // thread. Mixing layer enqueue with the renderer is unsupported.
        synchronizer.addRenderer(videoRenderer)
        synchronizer.addRenderer(audioRenderer)
    }

    func play(url: URL, headers: [String: String], keepPicture: Bool = false) {
        stop(removingDisplayedImage: !keepPicture)
        started = false
        videoFormat = nil
        audioFormat = nil
        audioClock.reset()
        audioReady = false
        audioSampleRate = 0
        paused = false
        lastVideoDTS = nil
        videoDuration = CMTime(value: 1, timescale: 60)
        waitingForKeyframe = true
        playStartedAt = CFAbsoluteTimeGetCurrent()
        firstFrameMs = nil
        lastReceivedVideoTS = nil
        liveEdgeCatchUps = 0
        audioRenderer.volume = volume
        startMetrics()
        task = Task { [weak self] in
            await self?.read(url: url, headers: headers)
        }
    }

    func stop(removingDisplayedImage: Bool = true) {
        task?.cancel()
        task = nil
        metricsTask?.cancel()
        metricsTask = nil
        synchronizer.rate = 0
        videoRenderer.stopRequestingMediaData()
        audioRenderer.stopRequestingMediaData()
        // Refresh keeps the last picture on screen until the new live-edge
        // keyframe arrives, so the viewer does not sit on a black frame.
        videoRenderer.flush(removingDisplayedImage: removingDisplayedImage)
        audioRenderer.flush()
        audioRenderer.volume = 0
        audioClock.reset()
        started = false
        paused = false
    }

    func setPaused(_ paused: Bool) {
        self.paused = paused
        guard started else { return }
        synchronizer.rate = paused ? 0 : 1
    }

    func setVolume(_ volume: Float) {
        self.volume = max(0, min(1, volume))
        audioRenderer.volume = self.volume
    }

    private func read(url: URL, headers: [String: String]) async {
        let stream = HTTPByteStream()
        var governor = LiveEdgeGovernor()
        do {
            var buffer = Data()
            var headerParsed = false
            for try await chunk in stream.chunks(url: url, headers: headers) {
                if Task.isCancelled {
                    stream.cancel()
                    return
                }
                buffer.append(chunk)
                if !headerParsed {
                    guard buffer.count >= 13 else { continue }
                    guard buffer.starts(with: Data("FLV".utf8)) else {
                        stream.cancel()
                        await fail("返回的不是 FLV 直播流")
                        return
                    }
                    buffer.removeSubrange(0..<13)
                    headerParsed = true
                }
                // Bilibili HTTP-FLV opens with several seconds of GOP cache.
                // Hold that burst, then start at the newest keyframe so playback
                // sits on the live edge instead of playing the cache in order.
                var arrived: [FLVTag] = []
                while let tag = popTag(from: &buffer) {
                    arrived.append(tag)
                }
                try await emit(governor.ingest(arrived, now: CFAbsoluteTimeGetCurrent()), governor: &governor)
                try await emit(governor.flushIfDue(now: CFAbsoluteTimeGetCurrent()), governor: &governor)
            }
            try await emit(governor.flushIfDue(now: CFAbsoluteTimeGetCurrent() + LiveEdgeGovernor.maxCatchUpSeconds), governor: &governor)
            if !Task.isCancelled {
                await fail("直播流已结束")
            }
        } catch is CancellationError {
            stream.cancel()
        } catch {
            stream.cancel()
            await fail(error.localizedDescription)
        }
    }

    private func emit(_ tags: [FLVTag], governor: inout LiveEdgeGovernor) async throws {
        if governor.consumeResync() {
            resyncForLiveEdge()
        }
        for tag in tags {
            if shouldCatchUpDuringPlayback(tag) {
                resyncForLiveEdge()
                governor.notePlaybackCatchUp()
            }
            try await handle(tag)
        }
    }

    private func shouldCatchUpDuringPlayback(_ tag: FLVTag) -> Bool {
        guard started, !paused, firstFrameMs != nil, LiveEdgeGovernor.isVideoKeyframe(tag) else { return false }
        let playheadMs = Int((CMTimeGetSeconds(synchronizer.currentTime()) * 1000).rounded())
        // Stay smooth: only jump when playback is clearly behind the newest
        // frame the CDN has already delivered. A short renderer queue is normal.
        return tag.timestamp - playheadMs > LiveEdgeGovernor.playbackLagLimitMs
    }

    private func resyncForLiveEdge() {
        videoRenderer.flush(removingDisplayedImage: false)
        audioRenderer.flush()
        audioClock.reset()
        waitingForKeyframe = true
        started = false
        lastVideoDTS = nil
        synchronizer.rate = 0
        liveEdgeCatchUps += 1
    }

    private func popTag(from buffer: inout Data) -> FLVTag? {
        guard buffer.count >= 11 else { return nil }
        let type = buffer[buffer.startIndex]
        let size = int24(buffer, 1)
        let total = 11 + size + 4
        guard buffer.count >= total else { return nil }
        let timestamp = int24(buffer, 4) | (Int(buffer[buffer.startIndex + 7]) << 24)
        let payload = buffer.subdata(in: (buffer.startIndex + 11)..<(buffer.startIndex + 11 + size))
        buffer.removeSubrange(buffer.startIndex..<(buffer.startIndex + total))
        return FLVTag(type: type, timestamp: timestamp, payload: payload)
    }

    private func handle(_ tag: FLVTag) async throws {
        switch tag.type {
        case 9:
            try await handleVideo(tag)
        case 8:
            try await handleAudio(tag)
        default:
            break
        }
    }

    private func handleVideo(_ tag: FLVTag) async throws {
        let data = tag.payload
        guard data.count > 5 else { return }
        lastReceivedVideoTS = tag.timestamp
        let codec = data[data.startIndex] & 0x0f
        let packetType = data[data.startIndex + 1]
        let composition = int24(data, 2)
        let body = data.subdata(in: (data.startIndex + 5)..<data.endIndex)
        if codec == 7 {
            if packetType == 0 {
                videoFormat = try avcFormat(body)
                codecName = decodeLabel(codec: "H.264")
                publishStatus()
            } else if packetType == 1, let videoFormat {
                let dts = CMTime(value: CMTimeValue(tag.timestamp), timescale: 1000)
                let pts = CMTime(value: CMTimeValue(tag.timestamp + signed24(composition)), timescale: 1000)
                try await enqueueVideo(body, format: videoFormat, pts: pts, dts: dts, keyframe: (data[data.startIndex] >> 4) == 1)
            }
        } else if codec == 12 {
            if packetType == 0 {
                videoFormat = try hevcFormat(body)
                codecName = decodeLabel(codec: "HEVC")
                publishStatus()
            } else if packetType == 1, let videoFormat {
                let dts = CMTime(value: CMTimeValue(tag.timestamp), timescale: 1000)
                let pts = CMTime(value: CMTimeValue(tag.timestamp + signed24(composition)), timescale: 1000)
                try await enqueueVideo(body, format: videoFormat, pts: pts, dts: dts, keyframe: (data[data.startIndex] >> 4) == 1)
            }
        }
    }

    private func handleAudio(_ tag: FLVTag) async throws {
        let data = tag.payload
        guard data.count > 2 else { return }
        let soundFormat = data[data.startIndex] >> 4
        guard soundFormat == 10 else { return }
        let packetType = data[data.startIndex + 1]
        var body = data.subdata(in: (data.startIndex + 2)..<data.endIndex)
        if packetType == 0 {
            let config = try AACAudioConfig.parse(body)
            audioFormat = try aacFormat(config)
            audioClock = AACSampleClock(sampleRate: Int32(config.sampleRate), framesPerPacket: Int32(config.framesPerPacket))
            audioSampleRate = config.sampleRate
            audioReady = audioRenderer.status != .failed
        } else if packetType == 1, let audioFormat {
            body = stripADTS(body)
            guard !body.isEmpty else { return }
            let containerPTS = CMTime(value: CMTimeValue(tag.timestamp), timescale: 1000)
            let pts = audioClock.presentationTime(containerPTS: containerPTS)
            try await enqueueAudio(body, format: audioFormat, pts: pts)
            audioClock.advance()
            audioReady = audioRenderer.status != .failed
        }
    }

    private func enqueueVideo(_ data: Data, format: CMVideoFormatDescription, pts: CMTime, dts: CMTime, keyframe: Bool) async throws {
        if videoRenderer.requiresFlushToResumeDecoding {
            videoRenderer.flush()
            waitingForKeyframe = true
        }
        if waitingForKeyframe && !keyframe { return }
        waitingForKeyframe = false
        if let lastVideoDTS {
            let delta = CMTimeSubtract(dts, lastVideoDTS)
            let seconds = CMTimeGetSeconds(delta)
            if seconds > 0.004 && seconds < 0.08 {
                videoDuration = delta
            }
        }
        lastVideoDTS = dts
        let sample = try sampleBuffer(data, format: format, pts: pts, dts: dts, duration: videoDuration, keyframe: keyframe)
        await waitUntilReady(video: true)
        videoRenderer.enqueue(sample)
        startIfNeeded(at: pts, videoKeyframe: keyframe)
        noteFirstFrameIfNeeded()
    }

    private func enqueueAudio(_ data: Data, format: CMAudioFormatDescription, pts: CMTime) async throws {
        let duration = CMTime(value: CMTimeValue(audioClock.framesPerPacket), timescale: CMTimeScale(audioClock.sampleRate))
        let sample = try sampleBuffer(data, format: format, pts: pts, dts: .invalid, duration: duration, keyframe: true)
        await waitUntilReady(video: false)
        audioRenderer.enqueue(sample)
    }

    private func waitUntilReady(video: Bool) async {
        if video {
            if videoRenderer.isReadyForMoreMediaData { return }
        } else if audioRenderer.isReadyForMoreMediaData {
            return
        }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let gate = ReadyGate(continuation)
            let queue = DispatchQueue.global(qos: .userInitiated)
            if video {
                videoRenderer.requestMediaDataWhenReady(on: queue) { [weak self] in
                    guard let self else {
                        gate.resume()
                        return
                    }
                    if self.videoRenderer.isReadyForMoreMediaData || Task.isCancelled {
                        self.videoRenderer.stopRequestingMediaData()
                        gate.resume()
                    }
                }
            } else {
                audioRenderer.requestMediaDataWhenReady(on: queue) { [weak self] in
                    guard let self else {
                        gate.resume()
                        return
                    }
                    if self.audioRenderer.isReadyForMoreMediaData || Task.isCancelled {
                        self.audioRenderer.stopRequestingMediaData()
                        gate.resume()
                    }
                }
            }
            queue.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                if video {
                    self?.videoRenderer.stopRequestingMediaData()
                } else {
                    self?.audioRenderer.stopRequestingMediaData()
                }
                gate.resume()
            }
        }
    }

    private func startIfNeeded(at time: CMTime, videoKeyframe: Bool) {
        guard !started, videoKeyframe else { return }
        started = true
        synchronizer.setRate(paused ? 0 : 1, time: time)
        publishStatus()
    }

    private func decodeLabel(codec: String) -> String {
        // AVSampleBufferDisplayLayer decodes through VideoToolbox. Creating a
        // second decompression session just to label the path costs extra work
        // at the start of every stream.
        return "\(codec) · VideoToolbox"
    }

    private func publishStatus() {
        let text = codecName
        DispatchQueue.main.async { [weak self] in
            self?.onStatus?(text)
        }
    }

    private func fail(_ message: String) async {
        await MainActor.run {
            onFailure?(message)
        }
    }

    private func startMetrics() {
        metricsTask?.cancel()
        metricsTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refreshMetrics()
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
        }
    }

    private func noteFirstFrameIfNeeded() {
        guard firstFrameMs == nil else { return }
        if #available(macOS 14.4, *), displayLayer.isReadyForDisplay {
            firstFrameMs = Int(((CFAbsoluteTimeGetCurrent() - playStartedAt) * 1000).rounded())
            writeMetrics(dropped: nil, total: nil, delay: nil)
        }
    }

    private func refreshMetrics() async {
        noteFirstFrameIfNeeded()
        guard #available(macOS 14.4, *) else {
            writeMetrics(dropped: nil, total: nil, delay: nil)
            return
        }
        let metrics = await videoRenderer.videoPerformanceMetrics
        writeMetrics(
            dropped: metrics?.numberOfDroppedFrames,
            total: metrics?.totalNumberOfFrames,
            delay: metrics?.totalAccumulatedFrameDelay
        )
    }

    private func writeMetrics(dropped: Int?, total: Int?, delay: TimeInterval?) {
        var payload: [String: Any] = [
            "qualityPath": "FLV",
            "codec": codecName,
            "started": started,
        ]
        if let firstFrameMs { payload["firstFrameMs"] = firstFrameMs }
        if let dropped { payload["droppedFrames"] = dropped }
        if let total { payload["totalFrames"] = total }
        if let delay { payload["accumulatedFrameDelay"] = delay }
        payload["liveEdgeCatchUps"] = liveEdgeCatchUps
        if started, let lastReceivedVideoTS {
            let playheadMs = Int((CMTimeGetSeconds(synchronizer.currentTime()) * 1000).rounded())
            payload["playheadLagMs"] = max(0, lastReceivedVideoTS - playheadMs)
        }
        guard JSONSerialization.isValidJSONObject(payload),
              let data = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted]) else { return }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("purelive-display-metrics.json")
        try? data.write(to: url, options: .atomic)
    }

    private func sampleBuffer(_ data: Data, format: CMFormatDescription, pts: CMTime, dts: CMTime, duration: CMTime, keyframe: Bool) throws -> CMSampleBuffer {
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
        var timing = CMSampleTimingInfo(duration: duration, presentationTimeStamp: pts, decodeTimeStamp: dts)
        var sampleSize = data.count
        var sample: CMSampleBuffer?
        let sampleStatus: OSStatus
        if format.mediaType == .audio {
            var packet = AudioStreamPacketDescription(
                mStartOffset: 0,
                mVariableFramesInPacket: 0,
                mDataByteSize: UInt32(data.count)
            )
            sampleStatus = CMAudioSampleBufferCreateReadyWithPacketDescriptions(
                allocator: kCFAllocatorDefault,
                dataBuffer: block,
                formatDescription: format,
                sampleCount: 1,
                presentationTimeStamp: pts,
                packetDescriptions: &packet,
                sampleBufferOut: &sample
            )
        } else {
            sampleStatus = CMSampleBufferCreateReady(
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
        }
        guard sampleStatus == noErr, let sample else { throw SiteError.message("无法创建解码样本") }
        if !keyframe, let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true) {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(dict, Unmanaged.passUnretained(kCMSampleAttachmentKey_NotSync).toOpaque(), Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        return sample
    }

    private func avcFormat(_ record: Data) throws -> CMVideoFormatDescription {
        guard record.count > 7 else { throw SiteError.message("H.264 配置无效") }
        var offset = 5
        let spsCount = Int(record[record.startIndex + offset] & 0x1f)
        offset += 1
        var sets: [Data] = []
        for _ in 0..<spsCount {
            guard offset + 2 <= record.count else { throw SiteError.message("H.264 SPS 无效") }
            let length = int16(record, offset)
            offset += 2
            sets.append(record.subdata(in: (record.startIndex + offset)..<(record.startIndex + offset + length)))
            offset += length
        }
        guard offset < record.count else { throw SiteError.message("H.264 PPS 缺失") }
        let ppsCount = Int(record[record.startIndex + offset])
        offset += 1
        for _ in 0..<ppsCount {
            let length = int16(record, offset)
            offset += 2
            sets.append(record.subdata(in: (record.startIndex + offset)..<(record.startIndex + offset + length)))
            offset += length
        }
        var format: CMVideoFormatDescription?
        let status = sets.withParameterSets { pointers, sizes, count in
            CMVideoFormatDescriptionCreateFromH264ParameterSets(
                allocator: kCFAllocatorDefault,
                parameterSetCount: count,
                parameterSetPointers: pointers,
                parameterSetSizes: sizes,
                nalUnitHeaderLength: 4,
                formatDescriptionOut: &format
            )
        }
        guard status == noErr, let format else { throw SiteError.message("无法创建 H.264 硬解格式") }
        return format
    }

    private func hevcFormat(_ record: Data) throws -> CMVideoFormatDescription {
        guard record.count > 23 else { throw SiteError.message("HEVC 配置无效") }
        var offset = 22
        let arrayCount = Int(record[record.startIndex + offset])
        offset += 1
        var sets: [Data] = []
        for _ in 0..<arrayCount {
            guard offset + 3 <= record.count else { break }
            offset += 1
            let nalCount = int16(record, offset)
            offset += 2
            for _ in 0..<nalCount {
                let length = int16(record, offset)
                offset += 2
                guard offset + length <= record.count else { break }
                sets.append(record.subdata(in: (record.startIndex + offset)..<(record.startIndex + offset + length)))
                offset += length
            }
        }
        guard sets.count >= 3 else { throw SiteError.message("HEVC 参数集不完整") }
        var format: CMVideoFormatDescription?
        let status = sets.withParameterSets { pointers, sizes, count in
            CMVideoFormatDescriptionCreateFromHEVCParameterSets(
                allocator: kCFAllocatorDefault,
                parameterSetCount: count,
                parameterSetPointers: pointers,
                parameterSetSizes: sizes,
                nalUnitHeaderLength: 4,
                extensions: nil,
                formatDescriptionOut: &format
            )
        }
        guard status == noErr, let format else { throw SiteError.message("无法创建 HEVC 硬解格式") }
        return format
    }

    private func aacFormat(_ config: AACAudioConfig) throws -> CMAudioFormatDescription {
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

    private func stripADTS(_ data: Data) -> Data {
        guard data.count >= 7, data[data.startIndex] == 0xff, data[data.startIndex + 1] & 0xf0 == 0xf0 else {
            return data
        }
        let header = (data[data.startIndex + 1] & 0x01) == 0 ? 9 : 7
        guard data.count > header else { return Data() }
        return data.subdata(in: (data.startIndex + header)..<data.endIndex)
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

struct FLVTag {
    var type: UInt8
    var timestamp: Int
    var payload: Data
}

/// Drops the CDN GOP cache that HTTP-FLV sends at connect, then keeps playback
/// near the newest keyframe. Quality is unchanged: skipped tags are only the
/// already-late backlog, never a lower resolution or frame rate.
struct LiveEdgeGovernor {
    static let maxCatchUpSeconds = 1.15
    static let minCatchUpSeconds = 0.28
    static let playbackLagLimitMs = 2_400

    private var pending: [FLVTag] = []
    private var catchingUp = true
    private var firstVideoWall: CFAbsoluteTime?
    private var firstVideoTS: Int?
    private var lastVideoTS: Int?
    private var lastBacklog = 0.0
    private var backlogStableSince: CFAbsoluteTime?
    private var needsResync = false

    mutating func ingest(_ tags: [FLVTag], now: CFAbsoluteTime) -> [FLVTag] {
        var output: [FLVTag] = []
        for tag in tags {
            note(tag, now: now)
            if catchingUp {
                pending.append(tag)
            } else {
                output.append(tag)
            }
        }
        if catchingUp, shouldFinish(now: now) {
            output.append(contentsOf: finishCatchUp())
        }
        return output
    }

    mutating func flushIfDue(now: CFAbsoluteTime) -> [FLVTag] {
        guard catchingUp, firstVideoWall != nil, shouldFinish(now: now) else { return [] }
        return finishCatchUp()
    }

    mutating func consumeResync() -> Bool {
        let value = needsResync
        needsResync = false
        return value
    }

    mutating func notePlaybackCatchUp() {
        needsResync = false
    }

    static func trimToLiveEdge(_ tags: [FLVTag]) -> [FLVTag] {
        guard let keyIndex = tags.lastIndex(where: isVideoKeyframe) else { return tags }
        var configs: [FLVTag] = []
        var seenVideoConfig = false
        var seenAudioConfig = false
        for tag in tags[..<keyIndex] {
            if isVideoConfig(tag), !seenVideoConfig {
                configs.append(tag)
                seenVideoConfig = true
            } else if isAudioConfig(tag), !seenAudioConfig {
                configs.append(tag)
                seenAudioConfig = true
            } else if isVideoConfig(tag) {
                if let index = configs.lastIndex(where: isVideoConfig) {
                    configs[index] = tag
                } else {
                    configs.append(tag)
                }
            } else if isAudioConfig(tag) {
                if let index = configs.lastIndex(where: isAudioConfig) {
                    configs[index] = tag
                } else {
                    configs.append(tag)
                }
            }
        }
        return configs + Array(tags[keyIndex...])
    }

    static func isVideoKeyframe(_ tag: FLVTag) -> Bool {
        guard tag.type == 9, tag.payload.count > 1 else { return false }
        let frameType = tag.payload[tag.payload.startIndex] >> 4
        let packetType = tag.payload[tag.payload.startIndex + 1]
        return frameType == 1 && packetType == 1
    }

    private mutating func note(_ tag: FLVTag, now: CFAbsoluteTime) {
        guard tag.type == 9, tag.payload.count > 1 else { return }
        let packetType = tag.payload[tag.payload.startIndex + 1]
        guard packetType == 1 else { return }
        if firstVideoWall == nil {
            firstVideoWall = now
            firstVideoTS = tag.timestamp
        }
        lastVideoTS = tag.timestamp
        guard let firstVideoWall, let firstVideoTS, let lastVideoTS else { return }
        let media = Double(lastVideoTS - firstVideoTS) / 1000
        let wall = now - firstVideoWall
        let backlog = media - wall
        if backlog > lastBacklog + 0.12 {
            lastBacklog = backlog
            backlogStableSince = now
        } else if backlogStableSince == nil {
            backlogStableSince = now
        }
    }

    private func shouldFinish(now: CFAbsoluteTime) -> Bool {
        guard let firstVideoWall else { return false }
        let elapsed = now - firstVideoWall
        if elapsed >= Self.maxCatchUpSeconds { return true }
        guard elapsed >= Self.minCatchUpSeconds, lastVideoTS != nil else { return false }
        if let backlogStableSince, now - backlogStableSince >= 0.18, lastBacklog >= 0.8 {
            return true
        }
        // A stream that never dumps a cache can start as soon as a keyframe exists.
        return lastBacklog < 0.8 && pending.contains(where: Self.isVideoKeyframe)
    }

    private mutating func finishCatchUp() -> [FLVTag] {
        catchingUp = false
        let trimmed = Self.trimToLiveEdge(pending)
        pending.removeAll()
        needsResync = false
        return trimmed
    }

    private static func isVideoConfig(_ tag: FLVTag) -> Bool {
        tag.type == 9 && tag.payload.count > 1 && tag.payload[tag.payload.startIndex + 1] == 0
    }

    private static func isAudioConfig(_ tag: FLVTag) -> Bool {
        tag.type == 8 && tag.payload.count > 1 && tag.payload[tag.payload.startIndex + 1] == 0
    }
}

/// Live FLV never ends, so the player reads response chunks instead of waiting
/// for a complete download or iterating one byte at a time.
private final class HTTPByteStream: NSObject, URLSessionDataDelegate {
    private var continuation: AsyncThrowingStream<Data, Error>.Continuation?
    private var session: URLSession?
    private var task: URLSessionDataTask?
    private var finished = false

    func chunks(url: URL, headers: [String: String]) -> AsyncThrowingStream<Data, Error> {
        AsyncThrowingStream { continuation in
            self.continuation = continuation
            var request = URLRequest(url: url)
            request.cachePolicy = .reloadIgnoringLocalCacheData
            request.networkServiceType = .avStreaming
            headers.forEach { request.setValue($0.value, forHTTPHeaderField: $0.key) }
            let session = URLSession(configuration: .ephemeral, delegate: self, delegateQueue: nil)
            self.session = session
            let task = session.dataTask(with: request)
            self.task = task
            continuation.onTermination = { [weak self] _ in
                self?.cancel()
            }
            task.resume()
        }
    }

    func cancel() {
        task?.cancel()
        session?.invalidateAndCancel()
        finish()
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            finish(throwing: SiteError.message("直播流打开失败（HTTP \(http.statusCode)）"))
            completionHandler(.cancel)
            return
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        continuation?.yield(data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error, (error as NSError).code != NSURLErrorCancelled {
            finish(throwing: error)
        } else {
            finish()
        }
        session.finishTasksAndInvalidate()
    }

    private func finish(throwing error: Error? = nil) {
        guard !finished else { return }
        finished = true
        if let error {
            continuation?.finish(throwing: error)
        } else {
            continuation?.finish()
        }
        continuation = nil
    }
}

private final class ReadyGate: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Never>?

    init(_ continuation: CheckedContinuation<Void, Never>) {
        self.continuation = continuation
    }

    func resume() {
        lock.lock()
        let pending = continuation
        continuation = nil
        lock.unlock()
        pending?.resume()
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

private func int24(_ data: Data, _ offset: Int) -> Int {
    let i = data.startIndex + offset
    return (Int(data[i]) << 16) | (Int(data[i + 1]) << 8) | Int(data[i + 2])
}

private func int16(_ data: Data, _ offset: Int) -> Int {
    let i = data.startIndex + offset
    return (Int(data[i]) << 8) | Int(data[i + 1])
}

private func signed24(_ value: Int) -> Int {
    value & 0x800000 == 0 ? value : value - 0x1000000
}

private extension Array where Element == Data {
    func withParameterSets<T>(_ body: (UnsafePointer<UnsafePointer<UInt8>>, UnsafePointer<Int>, Int) -> T) -> T {
        let buffers = map { data -> UnsafeMutablePointer<UInt8> in
            let pointer = UnsafeMutablePointer<UInt8>.allocate(capacity: data.count)
            data.copyBytes(to: pointer, count: data.count)
            return pointer
        }
        defer { buffers.forEach { $0.deallocate() } }
        let pointers = buffers.map { UnsafePointer($0) }
        let sizes = map(\.count)
        return pointers.withUnsafeBufferPointer { pointerBuffer in
            sizes.withUnsafeBufferPointer { sizeBuffer in
                body(pointerBuffer.baseAddress!, sizeBuffer.baseAddress!, count)
            }
        }
    }
}

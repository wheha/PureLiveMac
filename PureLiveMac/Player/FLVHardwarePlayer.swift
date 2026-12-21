import AVFoundation
import CoreMedia
import Foundation
import VideoToolbox

/// Plays HTTP-FLV with the system decode path. Compressed H.264/HEVC samples
/// are handed to AVSampleBufferDisplayLayer, which uses VideoToolbox.
final class FLVHardwarePlayer: NSObject {
    let displayLayer = AVSampleBufferDisplayLayer()
    private let audioRenderer = AVSampleBufferAudioRenderer()
    private let synchronizer = AVSampleBufferRenderSynchronizer()
    private let mediaQueue = DispatchQueue(label: "app.purelive.mac.media")
    private var task: Task<Void, Never>?
    private var videoFormat: CMVideoFormatDescription?
    private var audioFormat: CMAudioFormatDescription?
    private var audioClock = AACSampleClock(sampleRate: 48_000, framesPerPacket: 1_024)
    private var started = false
    private var videoPending: [CMSampleBuffer] = []
    private var audioPending: [CMSampleBuffer] = []
    private var videoRequesting = false
    private var audioRequesting = false
    private var lastVideoPTS: CMTime?
    private var playStartedAt: Date?
    private var firstVideoAt: Date?
    private var sawVideoKeyframe = false
    private var sawAudioSample = false
    private var clockStartTime: CMTime?
    private var metricsTimer: DispatchSourceTimer?
    private(set) var codecName = "VideoToolbox"
    private(set) var audioReady = false
    private(set) var audioSampleRate = 0
    private(set) var firstFrameMilliseconds: Int?
    private(set) var droppedFrames = 0
    private(set) var totalFrames = 0

    var onStatus: ((String) -> Void)?
    var onFailure: ((String) -> Void)?
    var onMetrics: ((Int?, Int, Int) -> Void)?

    override init() {
        super.init()
        displayLayer.videoGravity = .resizeAspect
        synchronizer.addRenderer(displayLayer.sampleBufferRenderer)
        synchronizer.addRenderer(audioRenderer)
    }

    func play(url: URL, headers: [String: String]) {
        stop()
        started = false
        videoFormat = nil
        audioFormat = nil
        audioClock.reset()
        audioReady = false
        audioSampleRate = 0
        lastVideoPTS = nil
        playStartedAt = Date()
        firstVideoAt = nil
        sawVideoKeyframe = false
        sawAudioSample = false
        clockStartTime = nil
        firstFrameMilliseconds = nil
        droppedFrames = 0
        totalFrames = 0
        startMetricsTimer()
        task = Task { [weak self] in
            await self?.read(url: url, headers: headers)
        }
    }

    func stop() {
        task?.cancel()
        task = nil
        metricsTimer?.cancel()
        metricsTimer = nil
        mediaQueue.sync {
            videoPending.removeAll()
            audioPending.removeAll()
            if videoRequesting {
                displayLayer.sampleBufferRenderer.stopRequestingMediaData()
                videoRequesting = false
            }
            if audioRequesting {
                audioRenderer.stopRequestingMediaData()
                audioRequesting = false
            }
        }
        synchronizer.rate = 0
        displayLayer.sampleBufferRenderer.flush()
        displayLayer.flushAndRemoveImage()
        audioRenderer.flush()
        audioClock.reset()
        started = false
        lastVideoPTS = nil
        playStartedAt = nil
        firstVideoAt = nil
        clockStartTime = nil
    }

    private func read(url: URL, headers: [String: String]) async {
        let stream = HTTPByteStream()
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
                while let tag = popTag(from: &buffer) {
                    try await handle(tag)
                }
            }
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
        let codec = data[data.startIndex] & 0x0f
        let packetType = data[data.startIndex + 1]
        let composition = int24(data, 2)
        let body = data.subdata(in: (data.startIndex + 5)..<data.endIndex)
        if codec == 7 {
            if packetType == 0 {
                videoFormat = try avcFormat(body)
                codecName = decodeLabel(codec: "H.264", format: videoFormat)
                publishStatus()
            } else if packetType == 1, let videoFormat {
                let pts = CMTime(value: CMTimeValue(tag.timestamp + signed24(composition)), timescale: 1000)
                try enqueueVideo(body, format: videoFormat, pts: pts, keyframe: (data[data.startIndex] >> 4) == 1)
            }
        } else if codec == 12 {
            if packetType == 0 {
                videoFormat = try hevcFormat(body)
                codecName = decodeLabel(codec: "HEVC", format: videoFormat)
                publishStatus()
            } else if packetType == 1, let videoFormat {
                let pts = CMTime(value: CMTimeValue(tag.timestamp + signed24(composition)), timescale: 1000)
                try enqueueVideo(body, format: videoFormat, pts: pts, keyframe: (data[data.startIndex] >> 4) == 1)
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
            try enqueueAudio(body, format: audioFormat, pts: pts)
            audioClock.advance()
            audioReady = audioRenderer.status != .failed
        }
    }

    private func enqueueVideo(_ data: Data, format: CMVideoFormatDescription, pts: CMTime, keyframe: Bool) throws {
        let duration = videoDuration(for: pts)
        let sample = try sampleBuffer(data, format: format, pts: pts, duration: duration, keyframe: keyframe, displayImmediately: keyframe && !sawVideoKeyframe)
        mediaQueue.async { [weak self] in
            guard let self else { return }
            self.videoPending.append(sample)
            if keyframe { self.sawVideoKeyframe = true }
            self.pumpVideo()
        }
    }

    private func enqueueAudio(_ data: Data, format: CMAudioFormatDescription, pts: CMTime) throws {
        let duration = CMTime(value: CMTimeValue(audioClock.framesPerPacket), timescale: CMTimeScale(audioClock.sampleRate))
        let sample = try sampleBuffer(data, format: format, pts: pts, duration: duration, keyframe: true, displayImmediately: false)
        mediaQueue.async { [weak self] in
            guard let self else { return }
            self.audioPending.append(sample)
            self.sawAudioSample = true
            self.pumpAudio()
        }
    }

    private func videoDuration(for pts: CMTime) -> CMTime {
        defer { lastVideoPTS = pts }
        guard let lastVideoPTS else { return CMTime(value: 1, timescale: 30) }
        let delta = CMTimeSubtract(pts, lastVideoPTS)
        let seconds = CMTimeGetSeconds(delta)
        if seconds > 0.001, seconds < 0.2 {
            return delta
        }
        return CMTime(value: 1, timescale: 30)
    }

    private func pumpVideo() {
        let renderer = displayLayer.sampleBufferRenderer
        if renderer.isReadyForMoreMediaData {
            drainVideo()
            return
        }
        guard !videoRequesting else { return }
        videoRequesting = true
        renderer.requestMediaDataWhenReady(on: mediaQueue) { [weak self] in
            self?.drainVideo()
        }
    }

    private func drainVideo() {
        let renderer = displayLayer.sampleBufferRenderer
        while renderer.isReadyForMoreMediaData, !videoPending.isEmpty {
            let sample = videoPending.removeFirst()
            renderer.enqueue(sample)
            noteFirstFrameIfNeeded()
            rememberClockStart(sample.presentationTimeStamp)
            startIfNeeded()
        }
        if videoPending.isEmpty, videoRequesting {
            renderer.stopRequestingMediaData()
            videoRequesting = false
        }
    }

    private func pumpAudio() {
        if audioRenderer.isReadyForMoreMediaData {
            drainAudio()
            return
        }
        guard !audioRequesting else { return }
        audioRequesting = true
        audioRenderer.requestMediaDataWhenReady(on: mediaQueue) { [weak self] in
            self?.drainAudio()
        }
    }

    private func drainAudio() {
        while audioRenderer.isReadyForMoreMediaData, !audioPending.isEmpty {
            let sample = audioPending.removeFirst()
            audioRenderer.enqueue(sample)
            rememberClockStart(sample.presentationTimeStamp)
            startIfNeeded()
        }
        if audioPending.isEmpty, audioRequesting {
            audioRenderer.stopRequestingMediaData()
            audioRequesting = false
        }
    }

    private func rememberClockStart(_ time: CMTime) {
        guard clockStartTime == nil, time.isValid, !time.isIndefinite else { return }
        clockStartTime = time
    }

    private func startIfNeeded() {
        guard !started, playStartedAt != nil, let clockStartTime else { return }
        guard sawVideoKeyframe else { return }
        if !sawAudioSample, let firstVideoAt, Date().timeIntervalSince(firstVideoAt) < 0.35 {
            mediaQueue.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                self?.startIfNeeded()
            }
            return
        }
        started = true
        synchronizer.setRate(1, time: clockStartTime)
        publishStatus()
    }

    private func noteFirstFrameIfNeeded() {
        guard firstFrameMilliseconds == nil, let playStartedAt else { return }
        if firstVideoAt == nil { firstVideoAt = Date() }
        firstFrameMilliseconds = Int(Date().timeIntervalSince(playStartedAt) * 1000)
        publishMetrics()
    }

    private func startMetricsTimer() {
        metricsTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: mediaQueue)
        timer.schedule(deadline: .now() + 1, repeating: 2)
        timer.setEventHandler { [weak self] in
            self?.refreshMetrics()
        }
        metricsTimer = timer
        timer.resume()
    }

    private func refreshMetrics() {
        guard #available(macOS 14.4, *) else { return }
        displayLayer.sampleBufferRenderer.loadVideoPerformanceMetrics { [weak self] metrics in
            guard let self, let metrics else { return }
            self.mediaQueue.async {
                self.droppedFrames = metrics.numberOfDroppedFrames
                self.totalFrames = metrics.totalNumberOfFrames
                self.publishMetrics()
            }
        }
    }

    private func decodeLabel(codec: String, format: CMVideoFormatDescription?) -> String {
        let codecType: CMVideoCodecType = codec == "HEVC" ? kCMVideoCodecType_HEVC : kCMVideoCodecType_H264
        if VTIsHardwareDecodeSupported(codecType) {
            return "\(codec) · VideoToolbox"
        }
        _ = format
        return "\(codec) · 软件解码"
    }

    private func publishStatus() {
        let text = codecName
        DispatchQueue.main.async { [weak self] in
            self?.onStatus?(text)
        }
        publishMetrics()
    }

    private func publishMetrics() {
        let first = firstFrameMilliseconds
        let dropped = droppedFrames
        let total = totalFrames
        DispatchQueue.main.async { [weak self] in
            self?.onMetrics?(first, dropped, total)
        }
    }

    private func fail(_ message: String) async {
        await MainActor.run {
            onFailure?(message)
        }
    }

    private func sampleBuffer(_ data: Data, format: CMFormatDescription, pts: CMTime, duration: CMTime, keyframe: Bool, displayImmediately: Bool) throws -> CMSampleBuffer {
        let block = try makeBlockBuffer(data)
        var timing = CMSampleTimingInfo(duration: duration, presentationTimeStamp: pts, decodeTimeStamp: .invalid)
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
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true) {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            if !keyframe {
                CFDictionarySetValue(dict, Unmanaged.passUnretained(kCMSampleAttachmentKey_NotSync).toOpaque(), Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
            }
            if displayImmediately {
                CFDictionarySetValue(dict, Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(), Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
            }
        }
        return sample
    }

    private func makeBlockBuffer(_ data: Data) throws -> CMBlockBuffer {
        let payload = SamplePayload(data)
        var source = CMBlockBufferCustomBlockSource(
            version: kCMBlockBufferCustomBlockSourceVersion,
            AllocateBlock: nil,
            FreeBlock: { refCon, _, _ in
                guard let refCon else { return }
                Unmanaged<SamplePayload>.fromOpaque(refCon).release()
            },
            refCon: Unmanaged.passRetained(payload).toOpaque()
        )
        var block: CMBlockBuffer?
        let status = payload.data.withUnsafeBytes { raw -> OSStatus in
            guard let base = raw.baseAddress else { return -1 }
            return CMBlockBufferCreateWithMemoryBlock(
                allocator: kCFAllocatorDefault,
                memoryBlock: UnsafeMutableRawPointer(mutating: base),
                blockLength: data.count,
                blockAllocator: kCFAllocatorNull,
                customBlockSource: &source,
                offsetToData: 0,
                dataLength: data.count,
                flags: 0,
                blockBufferOut: &block
            )
        }
        guard status == kCMBlockBufferNoErr, let block else {
            Unmanaged.passUnretained(payload).release()
            throw SiteError.message("无法创建媒体缓冲")
        }
        return block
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

private final class SamplePayload {
    let data: Data
    init(_ data: Data) { self.data = data }
}

private struct FLVTag {
    var type: UInt8
    var timestamp: Int
    var payload: Data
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

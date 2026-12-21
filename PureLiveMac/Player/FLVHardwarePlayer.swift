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
    private var task: Task<Void, Never>?
    private var renewalTask: Task<Void, Never>?
    private var stallTask: Task<Void, Never>?
    private var videoFormat: CMVideoFormatDescription?
    private var audioFormat: CMAudioFormatDescription?
    private var audioClock = AACSampleClock(sampleRate: 48_000, framesPerPacket: 1_024)
    private var started = false
    private var generation = 0
    private var awaitingKeyframe = false
    private var lastVideoTimestamp = -1
    private var lastChunkAt = Date()
    private(set) var codecName = "VideoToolbox"
    private(set) var audioReady = false
    private(set) var audioSampleRate = 0

    var onStatus: ((String) -> Void)?
    var onFailure: ((String) -> Void)?

    override init() {
        super.init()
        displayLayer.videoGravity = .resizeAspect
        synchronizer.addRenderer(displayLayer)
        synchronizer.addRenderer(audioRenderer)
    }

    func play(url: URL, headers: [String: String], keepPicture: Bool = false) {
        stop(keepPicture: keepPicture)
        started = false
        videoFormat = nil
        audioFormat = nil
        audioClock.reset()
        audioReady = false
        audioSampleRate = 0
        awaitingKeyframe = keepPicture
        lastVideoTimestamp = -1
        lastChunkAt = Date()
        let token = generation
        startStallWatch(token: token)
        task = Task { [weak self] in
            await self?.read(url: url, headers: headers, token: token, enqueue: true)
        }
    }

    /// Opens the replacement stream while the current picture keeps moving,
    /// then splices at the next keyframe. Used before a signed URL expires.
    func renew(url: URL, headers: [String: String]) {
        renewalTask?.cancel()
        let token = generation
        renewalTask = Task { [weak self] in
            await self?.readRenewal(url: url, headers: headers, token: token)
        }
    }

    func stop(keepPicture: Bool = false) {
        generation += 1
        task?.cancel()
        task = nil
        renewalTask?.cancel()
        renewalTask = nil
        stallTask?.cancel()
        stallTask = nil
        synchronizer.rate = 0
        if keepPicture {
            displayLayer.flush()
        } else {
            displayLayer.flushAndRemoveImage()
        }
        audioRenderer.flush()
        audioClock.reset()
        started = false
        awaitingKeyframe = false
    }

    private func read(url: URL, headers: [String: String], token: Int, enqueue: Bool) async {
        let stream = HTTPByteStream()
        do {
            var buffer = Data()
            var headerParsed = false
            for try await chunk in stream.chunks(url: url, headers: headers) {
                if Task.isCancelled || token != generation {
                    stream.cancel()
                    return
                }
                lastChunkAt = Date()
                buffer.append(chunk)
                if !headerParsed {
                    guard buffer.count >= 13 else { continue }
                    guard buffer.starts(with: Data("FLV".utf8)) else {
                        stream.cancel()
                        await fail("返回的不是 FLV 直播流", token: token)
                        return
                    }
                    buffer.removeSubrange(0..<13)
                    headerParsed = true
                }
                while let tag = popTag(from: &buffer) {
                    if enqueue {
                        try await handle(tag)
                    }
                }
            }
            if !Task.isCancelled, token == generation {
                await fail("直播流已结束", token: token)
            }
        } catch is CancellationError {
            stream.cancel()
        } catch {
            stream.cancel()
            if token == generation, !Task.isCancelled {
                await fail(error.localizedDescription, token: token)
            }
        }
    }

    private func readRenewal(url: URL, headers: [String: String], token: Int) async {
        let stream = HTTPByteStream()
        do {
            var buffer = Data()
            var headerParsed = false
            var pending: [FLVTag] = []
            var sawKeyframe = false
            for try await chunk in stream.chunks(url: url, headers: headers) {
                if Task.isCancelled || token != generation {
                    stream.cancel()
                    return
                }
                buffer.append(chunk)
                if !headerParsed {
                    guard buffer.count >= 13 else { continue }
                    guard buffer.starts(with: Data("FLV".utf8)) else {
                        stream.cancel()
                        return
                    }
                    buffer.removeSubrange(0..<13)
                    headerParsed = true
                }
                while let tag = popTag(from: &buffer) {
                    if !sawKeyframe {
                        pending.append(tag)
                        if isVideoKeyframe(tag) {
                            sawKeyframe = true
                            await splice(pending: pending, token: token)
                            pending.removeAll()
                        }
                        continue
                    }
                    try await handle(tag)
                }
            }
            if sawKeyframe, !Task.isCancelled, token == generation {
                await fail("直播流已结束", token: token)
            }
        } catch is CancellationError {
            stream.cancel()
        } catch {
            stream.cancel()
        }
    }

    private func splice(pending: [FLVTag], token: Int) async {
        guard token == generation else { return }
        task?.cancel()
        task = renewalTask
        renewalTask = nil
        stallTask?.cancel()
        lastChunkAt = Date()
        startStallWatch(token: token)
        displayLayer.flush()
        audioRenderer.flush()
        audioClock.reset()
        started = false
        awaitingKeyframe = false
        let keyframeTime = pending.last(where: isVideoKeyframe)?.timestamp ?? -1
        let cutoff: Int
        if lastVideoTimestamp >= 0, keyframeTime >= 0, keyframeTime + 2_000 >= lastVideoTimestamp {
            cutoff = lastVideoTimestamp
        } else {
            cutoff = -1
        }
        for tag in pending {
            try? await handle(tag, droppingOlderThan: cutoff)
        }
    }

    private func startStallWatch(token: Int) {
        stallTask?.cancel()
        stallTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard let self, token == self.generation else { return }
                if Date().timeIntervalSince(self.lastChunkAt) >= StreamRenewal.stallTimeout {
                    await self.fail("直播流卡住", token: token)
                    return
                }
            }
        }
    }

    private func isVideoKeyframe(_ tag: FLVTag) -> Bool {
        guard tag.type == 9, tag.payload.count > 1 else { return false }
        let packetType = tag.payload[tag.payload.startIndex + 1]
        return packetType == 1 && (tag.payload[tag.payload.startIndex] >> 4) == 1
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

    private func handle(_ tag: FLVTag, droppingOlderThan cutoff: Int = -1) async throws {
        if cutoff >= 0, tag.timestamp <= cutoff, tag.type == 9 || tag.type == 8 {
            return
        }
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
        let keyframe = (data[data.startIndex] >> 4) == 1
        if codec == 7 {
            if packetType == 0 {
                videoFormat = try avcFormat(body)
                codecName = decodeLabel(codec: "H.264", format: videoFormat)
                publishStatus()
            } else if packetType == 1, let videoFormat {
                if awaitingKeyframe, !keyframe { return }
                awaitingKeyframe = false
                lastVideoTimestamp = tag.timestamp
                let pts = CMTime(value: CMTimeValue(tag.timestamp + signed24(composition)), timescale: 1000)
                try await enqueueVideo(body, format: videoFormat, pts: pts, keyframe: keyframe)
            }
        } else if codec == 12 {
            if packetType == 0 {
                videoFormat = try hevcFormat(body)
                codecName = decodeLabel(codec: "HEVC", format: videoFormat)
                publishStatus()
            } else if packetType == 1, let videoFormat {
                if awaitingKeyframe, !keyframe { return }
                awaitingKeyframe = false
                lastVideoTimestamp = tag.timestamp
                let pts = CMTime(value: CMTimeValue(tag.timestamp + signed24(composition)), timescale: 1000)
                try await enqueueVideo(body, format: videoFormat, pts: pts, keyframe: keyframe)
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

    private func enqueueVideo(_ data: Data, format: CMVideoFormatDescription, pts: CMTime, keyframe: Bool) async throws {
        let sample = try sampleBuffer(data, format: format, pts: pts, duration: CMTime(value: 1, timescale: 30), keyframe: keyframe)
        await waitUntilReady { self.displayLayer.isReadyForMoreMediaData }
        displayLayer.enqueue(sample)
        startIfNeeded(at: pts)
    }

    private func enqueueAudio(_ data: Data, format: CMAudioFormatDescription, pts: CMTime) async throws {
        let duration = CMTime(value: CMTimeValue(audioClock.framesPerPacket), timescale: CMTimeScale(audioClock.sampleRate))
        let sample = try sampleBuffer(data, format: format, pts: pts, duration: duration, keyframe: true)
        await waitUntilReady { self.audioRenderer.isReadyForMoreMediaData }
        audioRenderer.enqueue(sample)
        startIfNeeded(at: pts)
    }

    private func waitUntilReady(_ isReady: () -> Bool) async {
        let deadline = Date().addingTimeInterval(1.5)
        while !isReady(), Date() < deadline, !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 4_000_000)
        }
    }

    private func startIfNeeded(at time: CMTime) {
        guard !started else { return }
        started = true
        synchronizer.setRate(1, time: time)
        publishStatus()
    }

    private func decodeLabel(codec: String, format: CMVideoFormatDescription?) -> String {
        guard let format, hardwareDecodeAvailable(for: format) else {
            return "\(codec) · 软件解码"
        }
        return "\(codec) · VideoToolbox"
    }

    private func hardwareDecodeAvailable(for format: CMVideoFormatDescription) -> Bool {
        var session: VTDecompressionSession?
        let status = VTDecompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            formatDescription: format,
            decoderSpecification: nil,
            imageBufferAttributes: nil,
            outputCallback: nil,
            decompressionSessionOut: &session
        )
        guard status == noErr, let session else { return false }
        defer { VTDecompressionSessionInvalidate(session) }
        var property: Unmanaged<CFTypeRef>?
        let copied = withUnsafeMutablePointer(to: &property) { pointer in
            VTSessionCopyProperty(
                session,
                key: kVTDecompressionPropertyKey_UsingHardwareAcceleratedVideoDecoder,
                allocator: kCFAllocatorDefault,
                valueOut: UnsafeMutableRawPointer(pointer)
            )
        }
        guard copied == noErr, let property else { return true }
        let value = property.takeRetainedValue()
        if let flag = value as? Bool { return flag }
        if let number = value as? NSNumber { return number.boolValue }
        return true
    }

    private func publishStatus() {
        let text = codecName
        DispatchQueue.main.async { [weak self] in
            self?.onStatus?(text)
        }
    }

    private func fail(_ message: String, token: Int) async {
        guard token == generation else { return }
        await MainActor.run {
            onFailure?(message)
        }
    }

    private func sampleBuffer(_ data: Data, format: CMFormatDescription, pts: CMTime, duration: CMTime, keyframe: Bool) throws -> CMSampleBuffer {
        var block: CMBlockBuffer?
        let status = data.withUnsafeBytes { raw -> OSStatus in
            CMBlockBufferCreateWithMemoryBlock(
                allocator: kCFAllocatorDefault,
                memoryBlock: nil,
                blockLength: data.count,
                blockAllocator: kCFAllocatorDefault,
                customBlockSource: nil,
                offsetToData: 0,
                dataLength: data.count,
                flags: 0,
                blockBufferOut: &block
            )
        }
        guard status == kCMBlockBufferNoErr, let block else { throw SiteError.message("无法创建媒体缓冲") }
        try data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            let replace = CMBlockBufferReplaceDataBytes(with: base, blockBuffer: block, offsetIntoDestination: 0, dataLength: data.count)
            guard replace == kCMBlockBufferNoErr else { throw SiteError.message("无法写入媒体缓冲") }
        }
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
            request.timeoutInterval = StreamRenewal.stallTimeout
            headers.forEach { request.setValue($0.value, forHTTPHeaderField: $0.key) }
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = StreamRenewal.stallTimeout
            config.timeoutIntervalForResource = 60 * 60 * 24
            config.waitsForConnectivity = false
            let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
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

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
    private var videoFormat: CMVideoFormatDescription?
    private var audioFormat: CMAudioFormatDescription?
    private var started = false
    private var paused = false
    private var volume: Float = 1
    private(set) var codecName = "VideoToolbox"
    private(set) var audioReady = false

    var onStatus: ((String) -> Void)?
    var onFailure: ((String) -> Void)?

    override init() {
        super.init()
        displayLayer.videoGravity = .resizeAspect
        synchronizer.addRenderer(displayLayer)
        synchronizer.addRenderer(audioRenderer)
    }

    func play(url: URL, headers: [String: String]) {
        stop()
        started = false
        paused = false
        videoFormat = nil
        audioFormat = nil
        audioReady = false
        audioRenderer.volume = volume
        task = Task { [weak self] in
            await self?.read(url: url, headers: headers)
        }
    }

    func stop() {
        task?.cancel()
        task = nil
        paused = false
        synchronizer.rate = 0
        displayLayer.flushAndRemoveImage()
        audioRenderer.flush()
    }

    func setPaused(_ paused: Bool) {
        self.paused = paused
        guard started else { return }
        synchronizer.rate = paused ? 0 : 1
    }

    func setVolume(_ volume: Float) {
        self.volume = min(max(volume, 0), 1)
        audioRenderer.volume = self.volume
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
                    try handle(tag)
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

    private func handle(_ tag: FLVTag) throws {
        switch tag.type {
        case 9:
            try handleVideo(tag)
        case 8:
            try handleAudio(tag)
        default:
            break
        }
    }

    private func handleVideo(_ tag: FLVTag) throws {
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

    private func handleAudio(_ tag: FLVTag) throws {
        let data = tag.payload
        guard data.count > 2 else { return }
        let soundFormat = data[data.startIndex] >> 4
        guard soundFormat == 10 else { return }
        let packetType = data[data.startIndex + 1]
        let body = data.subdata(in: (data.startIndex + 2)..<data.endIndex)
        if packetType == 0 {
            audioFormat = try aacFormat(body)
            audioReady = audioRenderer.status != .failed
        } else if packetType == 1, let audioFormat {
            let pts = CMTime(value: CMTimeValue(tag.timestamp), timescale: 1000)
            try enqueueAudio(body, format: audioFormat, pts: pts)
            audioReady = audioRenderer.status != .failed
        }
    }

    private func enqueueVideo(_ data: Data, format: CMVideoFormatDescription, pts: CMTime, keyframe: Bool) throws {
        let sample = try sampleBuffer(data, format: format, pts: pts, duration: CMTime(value: 1, timescale: 30), keyframe: keyframe)
        displayLayer.enqueue(sample)
        startIfNeeded(at: pts)
    }

    private func enqueueAudio(_ data: Data, format: CMAudioFormatDescription, pts: CMTime) throws {
        let sample = try sampleBuffer(data, format: format, pts: pts, duration: CMTime(value: 1024, timescale: 44100), keyframe: true)
        audioRenderer.enqueue(sample)
        startIfNeeded(at: pts)
    }

    private func startIfNeeded(at time: CMTime) {
        guard !started else { return }
        started = true
        synchronizer.setRate(paused ? 0 : 1, time: time)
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

    private func fail(_ message: String) async {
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

    private func aacFormat(_ asc: Data) throws -> CMAudioFormatDescription {
        guard asc.count >= 2 else { throw SiteError.message("AAC 配置无效") }
        let frequencyIndex = Int((asc[asc.startIndex] & 0x07) << 1 | (asc[asc.startIndex + 1] >> 7))
        let channels = Int((asc[asc.startIndex + 1] >> 3) & 0x0f)
        let rates = [96000, 88200, 64000, 48000, 44100, 32000, 24000, 22050, 16000, 12000, 11025, 8000, 7350]
        let sampleRate = frequencyIndex < rates.count ? rates[frequencyIndex] : 44100
        var asbd = AudioStreamBasicDescription(
            mSampleRate: Float64(sampleRate),
            mFormatID: kAudioFormatMPEG4AAC,
            mFormatFlags: 0,
            mBytesPerPacket: 0,
            mFramesPerPacket: 1024,
            mBytesPerFrame: 0,
            mChannelsPerFrame: UInt32(max(channels, 1)),
            mBitsPerChannel: 0,
            mReserved: 0
        )
        var format: CMAudioFormatDescription?
        let status = asc.withUnsafeBytes { raw -> OSStatus in
            CMAudioFormatDescriptionCreate(
                allocator: kCFAllocatorDefault,
                asbd: &asbd,
                layoutSize: 0,
                layout: nil,
                magicCookieSize: asc.count,
                magicCookie: raw.baseAddress,
                extensions: nil,
                formatDescriptionOut: &format
            )
        }
        guard status == noErr, let format else { throw SiteError.message("无法创建音频格式") }
        return format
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

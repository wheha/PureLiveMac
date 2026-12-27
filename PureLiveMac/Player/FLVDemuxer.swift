import CoreMedia
import Foundation

struct FLVTag: Equatable {
    var type: UInt8
    var timestamp: UInt32
    var payload: Data
}

/// Cursor-backed FLV byte buffer that avoids O(N) front memmoves per tag.
struct FLVByteBuffer {
    private(set) var storage = Data()
    private(set) var readOffset = 0
    private static let compactThreshold = 65_536

    var readableCount: Int {
        max(storage.count - readOffset, 0)
    }

    var isEmpty: Bool {
        readableCount == 0
    }

    mutating func append(_ chunk: Data) {
        guard !chunk.isEmpty else { return }
        if readOffset >= storage.count {
            storage.removeAll(keepingCapacity: true)
            readOffset = 0
        }
        storage.append(chunk)
    }

    mutating func reset() {
        storage.removeAll(keepingCapacity: true)
        readOffset = 0
    }

    func peekByte(at offset: Int) -> UInt8? {
        let index = storage.startIndex + readOffset + offset
        guard index >= storage.startIndex, index < storage.endIndex else { return nil }
        return storage[index]
    }

    /// Consumes the 9-byte FLV header and 4-byte PreviousTagSize0 (13 bytes total).
    /// Returns `true` if a valid header was consumed, `false` if more bytes are needed.
    /// Throws `SiteError.message` if the stream does not start with an FLV signature.
    mutating func popFLVHeader() throws -> Bool {
        guard readableCount >= 13 else { return false }
        guard peekByte(at: 0) == 0x46, // 'F'
              peekByte(at: 1) == 0x4c, // 'L'
              peekByte(at: 2) == 0x56  // 'V'
        else {
            throw SiteError.message("返回的不是 FLV 直播流")
        }
        let dataOffset = readUInt32BE(at: 5)
        let headerAndPrevTagSize = Int(max(dataOffset, 9)) + 4
        guard readableCount >= headerAndPrevTagSize else { return false }
        consume(headerAndPrevTagSize)
        return true
    }

    mutating func popTag() -> FLVTag? {
        guard readableCount >= 11 else { return nil }
        let tagType = peekByte(at: 0) ?? 0
        let dataSize = readUInt24BE(at: 1)
        let total = 11 + dataSize + 4
        guard readableCount >= total else { return nil }
        let tsLower = readUInt24BE(at: 4)
        let tsUpper = UInt32(peekByte(at: 7) ?? 0)
        let timestamp = (tsUpper << 24) | UInt32(tsLower)
        let payloadStart = storage.startIndex + readOffset + 11
        let payloadEnd = payloadStart + dataSize
        let payload = storage.subdata(in: payloadStart..<payloadEnd)
        consume(total)
        return FLVTag(type: tagType, timestamp: timestamp, payload: payload)
    }

    /// Yields a scoped Data slice directly from internal storage before consuming
    /// the tag bytes, avoiding an intermediate memcpy on every audio/video frame.
    mutating func popNextTag<T>(_ body: (_ type: UInt8, _ timestamp: UInt32, _ payload: Data) throws -> T) rethrows -> T? {
        guard readableCount >= 11 else { return nil }
        let tagType = peekByte(at: 0) ?? 0
        let dataSize = readUInt24BE(at: 1)
        let total = 11 + dataSize + 4
        guard readableCount >= total else { return nil }
        let tsLower = readUInt24BE(at: 4)
        let tsUpper = UInt32(peekByte(at: 7) ?? 0)
        let timestamp = (tsUpper << 24) | UInt32(tsLower)
        let payloadStart = storage.startIndex + readOffset + 11
        let payloadEnd = payloadStart + dataSize
        let result = try body(tagType, timestamp, storage[payloadStart..<payloadEnd])
        consume(total)
        return result
    }

    private mutating func consume(_ count: Int) {
        readOffset += count
        if readOffset >= storage.count {
            storage.removeAll(keepingCapacity: true)
            readOffset = 0
        } else if readOffset >= Self.compactThreshold && readOffset * 2 >= storage.count {
            let remainingStart = storage.startIndex + readOffset
            storage = Data(storage[remainingStart..<storage.endIndex])
            readOffset = 0
        }
    }

    private func readUInt24BE(at offset: Int) -> Int {
        let b0 = Int(peekByte(at: offset) ?? 0)
        let b1 = Int(peekByte(at: offset + 1) ?? 0)
        let b2 = Int(peekByte(at: offset + 2) ?? 0)
        return (b0 << 16) | (b1 << 8) | b2
    }

    private func readUInt32BE(at offset: Int) -> UInt32 {
        let b0 = UInt32(peekByte(at: offset) ?? 0)
        let b1 = UInt32(peekByte(at: offset + 1) ?? 0)
        let b2 = UInt32(peekByte(at: offset + 2) ?? 0)
        let b3 = UInt32(peekByte(at: offset + 3) ?? 0)
        return (b0 << 24) | (b1 << 16) | (b2 << 8) | b3
    }
}

/// Maps 32-bit unsigned FLV millisecond timestamps onto a monotonic Int64 timeline.
/// Supports seamless upstream splice transitions, 32-bit wraparound, and large jump re-basing.
struct FLVTimestampNormalizer {
    private let maxNormalJumpMs: Int64 = 10_000
    private let defaultStepMs: Int64 = 16
    private let wrapModulus: Int64 = 1 << 32

    private var offsetMs: Int64 = 0
    private var lastRawMs: UInt32?
    private var lastNormalizedMs: Int64?
    private var pendingSpliceAnchorMs: Int64?

    mutating func reset() {
        offsetMs = 0
        lastRawMs = nil
        lastNormalizedMs = nil
        pendingSpliceAnchorMs = nil
    }

    /// Re-bases the next incoming raw timestamp to continue seamlessly from `nextAnchorMs`.
    mutating func beginSplice(nextAnchorMs: Int64) {
        pendingSpliceAnchorMs = max(nextAnchorMs, (lastNormalizedMs ?? 0) + 1)
    }

    /// Primary timeline normalization driven by video tags.
    mutating func normalizeVideo(_ raw: UInt32) -> Int64 {
        let raw64 = Int64(raw)

        if let anchor = pendingSpliceAnchorMs {
            pendingSpliceAnchorMs = nil
            offsetMs = anchor - raw64
            lastRawMs = raw
            lastNormalizedMs = anchor
            return anchor
        }

        guard let prevRaw = lastRawMs, let prevNorm = lastNormalizedMs else {
            lastRawMs = raw
            let initial = raw64 + offsetMs
            lastNormalizedMs = initial
            return initial
        }

        // Ignore stray zero timestamps once a real video timeline is established.
        if raw == 0 && prevRaw > 10_000 {
            let target = prevNorm + defaultStepMs
            lastNormalizedMs = target
            return target
        }

        let rawDeltaSigned = raw64 - Int64(prevRaw)

        // Handle unsigned 32-bit timestamp wraparound (~49.7 days).
        if rawDeltaSigned < -(wrapModulus / 2) {
            offsetMs += wrapModulus
        } else if rawDeltaSigned > (wrapModulus / 2) {
            offsetMs -= wrapModulus
        } else if abs(rawDeltaSigned) > maxNormalJumpMs {
            // Sudden upstream discontinuity (encoder reset or CDN switch).
            let target = prevNorm + defaultStepMs
            offsetMs = target - raw64
            lastRawMs = raw
            lastNormalizedMs = target
            return target
        }

        let candidate = raw64 + offsetMs
        lastRawMs = raw
        if candidate < prevNorm {
            return prevNorm
        }
        lastNormalizedMs = candidate
        return candidate
    }

    /// Maps audio tags onto the video-owned timeline without ever mutating `offsetMs`.
    mutating func normalizeAudio(_ raw: UInt32) -> Int64 {
        guard let prevRaw = lastRawMs, let prevNorm = lastNormalizedMs else {
            return Int64(raw) + offsetMs
        }
        let raw64 = Int64(raw)
        var effectiveOffset = offsetMs
        let rawDeltaSigned = raw64 - Int64(prevRaw)
        if rawDeltaSigned < -(wrapModulus / 2) {
            effectiveOffset += wrapModulus
        } else if rawDeltaSigned > (wrapModulus / 2) {
            effectiveOffset -= wrapModulus
        } else if abs(rawDeltaSigned) > maxNormalJumpMs {
            return prevNorm
        }
        return raw64 + effectiveOffset
    }

    mutating func normalize(_ raw: UInt32) -> Int64 {
        normalizeVideo(raw)
    }
}

enum FLVVideoCodec: String, Equatable {
    case h264 = "H.264"
    case hevc = "HEVC"
    case av1 = "AV1"
}

enum FLVVideoPacket: Equatable {
    case config(codec: FLVVideoCodec, data: Data)
    case codedFrame(codec: FLVVideoCodec, isKeyframe: Bool, ctsMs: Int64, payload: Data)
}

enum FLVAudioPacket: Equatable {
    case aacConfig(Data)
    case aacFrame(Data)
}

/// Parses legacy FLV tags (AVC codec 7, legacy HEVC codec 12, AAC format 10)
/// and Veovera Enhanced FLV v1/v2 tags (avc1, hvc1, av01, mp4a).
enum FLVPacketParser {
    private static let fourCCAVC1: UInt32 = 0x61766331 // "avc1"
    private static let fourCCHVC1: UInt32 = 0x68766331 // "hvc1"
    private static let fourCCAV01: UInt32 = 0x61763031 // "av01"
    private static let fourCCMP4A: UInt32 = 0x6d703461 // "mp4a"

    static func parseVideo(_ payload: Data) -> FLVVideoPacket? {
        guard payload.count >= 2 else { return nil }
        let start = payload.startIndex
        let flags = payload[start]
        let isEnhanced = (flags & 0x80) != 0
        let frameType = (flags >> 4) & 0x07

        if isEnhanced {
            return parseEnhancedVideo(payload, frameType: frameType, packetType: flags & 0x0f)
        }
        return parseLegacyVideo(payload, frameType: frameType, codecID: flags & 0x0f)
    }

    static func parseAudio(_ payload: Data) -> FLVAudioPacket? {
        guard payload.count >= 2 else { return nil }
        let start = payload.startIndex
        let header = payload[start]
        let soundFormat = (header >> 4) & 0x0f

        if soundFormat == 10 {
            let packetType = payload[start + 1]
            let body = payload.subdata(in: (start + 2)..<payload.endIndex)
            if packetType == 0 {
                return body.isEmpty ? nil : .aacConfig(body)
            } else if packetType == 1 {
                let stripped = stripADTS(body)
                return stripped.isEmpty ? nil : .aacFrame(stripped)
            }
            return nil
        }

        // Enhanced FLV audio (soundFormat == 9, ExHeader).
        if soundFormat == 9 {
            guard payload.count >= 5 else { return nil }
            let audioPacketType = header & 0x0f
            // Skip ModEx (7), SequenceEnd (2), Multitrack (5).
            guard audioPacketType == 0 || audioPacketType == 1 else { return nil }
            let fourCC = uint32BE(payload, offset: 1)
            guard fourCC == fourCCMP4A else { return nil }
            let body = payload.subdata(in: (start + 5)..<payload.endIndex)
            if audioPacketType == 0 {
                return body.isEmpty ? nil : .aacConfig(body)
            } else {
                let stripped = stripADTS(body)
                return stripped.isEmpty ? nil : .aacFrame(stripped)
            }
        }

        return nil
    }

    static func stripADTS(_ data: Data) -> Data {
        let start = data.startIndex
        guard data.count >= 7,
              data[start] == 0xff,
              (data[start + 1] & 0xf0) == 0xf0
        else {
            return data
        }
        let headerSize = (data[start + 1] & 0x01) == 0 ? 9 : 7
        guard data.count > headerSize else { return Data() }
        return data.subdata(in: (start + headerSize)..<data.endIndex)
    }

    private static func parseLegacyVideo(_ payload: Data, frameType: UInt8, codecID: UInt8) -> FLVVideoPacket? {
        guard payload.count > 5 else { return nil }
        let start = payload.startIndex
        let codec: FLVVideoCodec
        switch codecID {
        case 7: codec = .h264
        case 12: codec = .hevc
        default: return nil
        }
        let packetType = payload[start + 1]
        let cts = signed24BE(payload, offset: 2)
        let body = payload.subdata(in: (start + 5)..<payload.endIndex)
        switch packetType {
        case 0:
            return body.isEmpty ? nil : .config(codec: codec, data: body)
        case 1:
            guard !body.isEmpty else { return nil }
            return .codedFrame(codec: codec, isKeyframe: frameType == 1, ctsMs: cts, payload: body)
        default:
            return nil
        }
    }

    private static func parseEnhancedVideo(_ payload: Data, frameType: UInt8, packetType: UInt8) -> FLVVideoPacket? {
        // Ignore VideoInfo/Command (frameType 5), SequenceEnd (2), ModEx (6), Multitrack (5).
        if frameType == 5 || packetType == 2 || packetType == 5 || packetType == 6 {
            return nil
        }
        guard payload.count >= 5 else { return nil }
        let start = payload.startIndex
        let fourCC = uint32BE(payload, offset: 1)
        let codec: FLVVideoCodec
        switch fourCC {
        case fourCCAVC1: codec = .h264
        case fourCCHVC1: codec = .hevc
        case fourCCAV01: codec = .av1
        default: return nil
        }
        let isKeyframe = frameType == 1

        switch packetType {
        case 0: // SequenceStart
            let body = payload.subdata(in: (start + 5)..<payload.endIndex)
            return body.isEmpty ? nil : .config(codec: codec, data: body)

        case 1: // CodedFrames
            if codec == .av1 {
                let body = payload.subdata(in: (start + 5)..<payload.endIndex)
                return body.isEmpty ? nil : .codedFrame(codec: codec, isKeyframe: isKeyframe, ctsMs: 0, payload: body)
            }
            guard payload.count > 8 else { return nil }
            let cts = signed24BE(payload, offset: 5)
            let body = payload.subdata(in: (start + 8)..<payload.endIndex)
            return body.isEmpty ? nil : .codedFrame(codec: codec, isKeyframe: isKeyframe, ctsMs: cts, payload: body)

        case 3: // CodedFramesX (no CTS field, CTS == 0)
            let body = payload.subdata(in: (start + 5)..<payload.endIndex)
            return body.isEmpty ? nil : .codedFrame(codec: codec, isKeyframe: isKeyframe, ctsMs: 0, payload: body)

        default:
            return nil
        }
    }

    private static func uint32BE(_ data: Data, offset: Int) -> UInt32 {
        let i = data.startIndex + offset
        return (UInt32(data[i]) << 24)
            | (UInt32(data[i + 1]) << 16)
            | (UInt32(data[i + 2]) << 8)
            | UInt32(data[i + 3])
    }

    private static func signed24BE(_ data: Data, offset: Int) -> Int64 {
        let i = data.startIndex + offset
        let raw = (Int(data[i]) << 16) | (Int(data[i + 1]) << 8) | Int(data[i + 2])
        let value = Int64((raw & 0x800000) == 0 ? raw : raw - 0x1000000)
        return (-5_000...5_000).contains(value) ? value : 0
    }
}

/// Format description builders for AVC (`avcC`), HEVC (`hvcC`), and AV1 (`av1C`).
enum FLVFormatBuilder {
    static func avcFormat(_ record: Data) throws -> CMVideoFormatDescription {
        guard record.count > 7 else { throw SiteError.message("H.264 配置无效") }
        let start = record.startIndex
        let rawNaluLength = Int(record[start + 4] & 0x03) + 1
        let naluLengthSize: Int32 = [1, 2, 4].contains(rawNaluLength) ? Int32(rawNaluLength) : 4
        var offset = 5
        let spsCount = Int(record[start + offset] & 0x1f)
        offset += 1
        var sets: [Data] = []
        for _ in 0..<spsCount {
            guard offset + 2 <= record.count else { throw SiteError.message("H.264 SPS 无效") }
            let length = uint16BE(record, offset: offset)
            offset += 2
            guard length > 0, offset + length <= record.count else { throw SiteError.message("H.264 SPS 长度无效") }
            sets.append(record.subdata(in: (start + offset)..<(start + offset + length)))
            offset += length
        }
        guard offset < record.count else { throw SiteError.message("H.264 PPS 缺失") }
        let ppsCount = Int(record[start + offset])
        offset += 1
        for _ in 0..<ppsCount {
            guard offset + 2 <= record.count else { throw SiteError.message("H.264 PPS 无效") }
            let length = uint16BE(record, offset: offset)
            offset += 2
            guard length > 0, offset + length <= record.count else { throw SiteError.message("H.264 PPS 长度无效") }
            sets.append(record.subdata(in: (start + offset)..<(start + offset + length)))
            offset += length
        }
        guard sets.count >= 2 else { throw SiteError.message("H.264 参数集不完整") }
        var format: CMVideoFormatDescription?
        let status = withParameterSets(sets) { pointers, sizes, count in
            CMVideoFormatDescriptionCreateFromH264ParameterSets(
                allocator: kCFAllocatorDefault,
                parameterSetCount: count,
                parameterSetPointers: pointers,
                parameterSetSizes: sizes,
                nalUnitHeaderLength: naluLengthSize,
                formatDescriptionOut: &format
            )
        }
        guard status == noErr, let format else { throw SiteError.message("无法创建 H.264 硬解格式") }
        return format
    }

    static func hevcFormat(_ record: Data) throws -> CMVideoFormatDescription {
        guard record.count > 23 else { throw SiteError.message("HEVC 配置无效") }
        let start = record.startIndex
        let rawNaluLength = Int(record[start + 21] & 0x03) + 1
        let naluLengthSize: Int32 = [1, 2, 4].contains(rawNaluLength) ? Int32(rawNaluLength) : 4
        var offset = 22
        let arrayCount = Int(record[start + offset])
        offset += 1
        var sets: [Data] = []
        for _ in 0..<arrayCount {
            guard offset + 3 <= record.count else { break }
            offset += 1
            let nalCount = uint16BE(record, offset: offset)
            offset += 2
            for _ in 0..<nalCount {
                guard offset + 2 <= record.count else { break }
                let length = uint16BE(record, offset: offset)
                offset += 2
                guard length > 0, offset + length <= record.count else { break }
                sets.append(record.subdata(in: (start + offset)..<(start + offset + length)))
                offset += length
            }
        }
        guard sets.count >= 3 else { throw SiteError.message("HEVC 参数集不完整") }
        var format: CMVideoFormatDescription?
        let status = withParameterSets(sets) { pointers, sizes, count in
            CMVideoFormatDescriptionCreateFromHEVCParameterSets(
                allocator: kCFAllocatorDefault,
                parameterSetCount: count,
                parameterSetPointers: pointers,
                parameterSetSizes: sizes,
                nalUnitHeaderLength: naluLengthSize,
                extensions: nil,
                formatDescriptionOut: &format
            )
        }
        guard status == noErr, let format else { throw SiteError.message("无法创建 HEVC 硬解格式") }
        return format
    }

    static func av1Format(_ config: Data) throws -> CMVideoFormatDescription {
        guard config.count >= 4 else { throw SiteError.message("AV1 配置无效") }
        let atoms: [String: Data] = ["av1C": config]
        let extensions: [String: Any] = [
            kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms as String: atoms,
        ]
        var format: CMVideoFormatDescription?
        // Parse nominal dimensions conservatively from sequence header if present;
        // VideoToolbox will read exact coded dimensions from the bitstream.
        let status = CMVideoFormatDescriptionCreate(
            allocator: kCFAllocatorDefault,
            codecType: kCMVideoCodecType_AV1,
            width: 1920,
            height: 1080,
            extensions: extensions as CFDictionary,
            formatDescriptionOut: &format
        )
        guard status == noErr, let format else { throw SiteError.message("当前设备无法创建 AV1 硬解格式") }
        return format
    }

    private static func uint16BE(_ data: Data, offset: Int) -> Int {
        let i = data.startIndex + offset
        return (Int(data[i]) << 8) | Int(data[i + 1])
    }

    private static func withParameterSets<T>(
        _ sets: [Data],
        _ body: (UnsafePointer<UnsafePointer<UInt8>>, UnsafePointer<Int>, Int) -> T
    ) -> T {
        let buffers = sets.map { data -> UnsafeMutablePointer<UInt8> in
            let ptr = UnsafeMutablePointer<UInt8>.allocate(capacity: data.count)
            data.copyBytes(to: ptr, count: data.count)
            return ptr
        }
        defer { buffers.forEach { $0.deallocate() } }
        let pointers = buffers.map { UnsafePointer($0) }
        let sizes = sets.map(\.count)
        return pointers.withUnsafeBufferPointer { pointerBuffer in
            sizes.withUnsafeBufferPointer { sizeBuffer in
                body(pointerBuffer.baseAddress!, sizeBuffer.baseAddress!, sets.count)
            }
        }
    }
}

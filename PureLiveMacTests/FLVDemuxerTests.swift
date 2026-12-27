import XCTest
@testable import PureLiveMac

final class FLVDemuxerTests: XCTestCase {
    func testByteBufferParsesFragmentedHeaderAndMultipleTagsWithCompaction() throws {
        var stream = makeFLVHeader()
        stream.append(makeFLVTag(type: 9, timestamp: 1_000, payload: Data([0x17, 0x00, 0x00, 0x00, 0x00, 0xaa, 0xbb])))
        stream.append(makeFLVTag(type: 8, timestamp: 0x01020304, payload: Data([0xaf, 0x01, 0x11, 0x22, 0x33])))

        var buffer = FLVByteBuffer()
        var headerParsed = false
        var tags: [FLVTag] = []

        // Feed 1 byte at a time to exercise every partial-boundary state.
        for byte in stream {
            buffer.append(Data([byte]))
            if !headerParsed {
                headerParsed = try buffer.popFLVHeader()
            }
            if headerParsed {
                while let tag = buffer.popTag() {
                    tags.append(tag)
                }
            }
        }

        XCTAssertTrue(headerParsed)
        XCTAssertEqual(tags.count, 2)
        XCTAssertEqual(tags[0].type, 9)
        XCTAssertEqual(tags[0].timestamp, 1_000)
        XCTAssertEqual(tags[0].payload, Data([0x17, 0x00, 0x00, 0x00, 0x00, 0xaa, 0xbb]))
        XCTAssertEqual(tags[1].type, 8)
        XCTAssertEqual(tags[1].timestamp, 0x01020304)
        XCTAssertEqual(buffer.readableCount, 0)
        XCTAssertEqual(buffer.readOffset, 0)
    }

    func testByteBufferRejectsNonFLVSignature() {
        var buffer = FLVByteBuffer()
        buffer.append(Data("NOT_AN_FLV_STREAM".utf8))
        XCTAssertThrowsError(try buffer.popFLVHeader())
    }

    func testByteBufferCompactsAfterThreshold() {
        var buffer = FLVByteBuffer()
        let bigPayload = Data(repeating: 0x42, count: 70_000)
        let tag = makeFLVTag(type: 9, timestamp: 100, payload: bigPayload)
        buffer.append(tag)
        buffer.append(Data([0x09, 0x00, 0x01])) // Partial trailing tag
        let parsed = buffer.popTag()
        XCTAssertNotNil(parsed)
        XCTAssertEqual(parsed?.payload.count, 70_000)
        XCTAssertEqual(buffer.readOffset, 0)
        XCTAssertEqual(buffer.readableCount, 3)
    }

    func testParsesLegacyAVCConfigAndNegativeCTSFrame() {
        let configPayload = Data([0x17, 0x00, 0x00, 0x00, 0x00, 0x01, 0x64])
        XCTAssertEqual(
            FLVPacketParser.parseVideo(configPayload),
            .config(codec: .h264, data: Data([0x01, 0x64]))
        )

        // Interframe (frameType=2), AVC (7), packetType=1, CTS = -40 (0xffffd8)
        let framePayload = Data([0x27, 0x01, 0xff, 0xff, 0xd8, 0x00, 0x00, 0x01, 0x65])
        XCTAssertEqual(
            FLVPacketParser.parseVideo(framePayload),
            .codedFrame(codec: .h264, isKeyframe: false, ctsMs: -40, payload: Data([0x00, 0x00, 0x01, 0x65]))
        )
    }

    func testParsesLegacyHEVCKeyframe() {
        let payload = Data([0x1c, 0x01, 0x00, 0x00, 0x21, 0xde, 0xad, 0xbe, 0xef])
        XCTAssertEqual(
            FLVPacketParser.parseVideo(payload),
            .codedFrame(codec: .hevc, isKeyframe: true, ctsMs: 0x21, payload: Data([0xde, 0xad, 0xbe, 0xef]))
        )
    }

    func testParsesEnhancedFLVHVC1AndAVC1Packets() {
        // ExHeader (0x80) | keyframe (1 << 4) | SequenceStart (0) + "hvc1"
        let seqStart = Data([0x90, 0x68, 0x76, 0x63, 0x31, 0x01, 0x02, 0x03])
        XCTAssertEqual(
            FLVPacketParser.parseVideo(seqStart),
            .config(codec: .hevc, data: Data([0x01, 0x02, 0x03]))
        )

        // ExHeader | interframe (2 << 4) | CodedFrames (1) + "hvc1" + CTS=66 (0x000042)
        let coded = Data([0xa1, 0x68, 0x76, 0x63, 0x31, 0x00, 0x00, 0x42, 0xaa, 0xbb])
        XCTAssertEqual(
            FLVPacketParser.parseVideo(coded),
            .codedFrame(codec: .hevc, isKeyframe: false, ctsMs: 66, payload: Data([0xaa, 0xbb]))
        )

        // ExHeader | keyframe (1 << 4) | CodedFramesX (3) + "avc1" (no CTS)
        let codedX = Data([0x93, 0x61, 0x76, 0x63, 0x31, 0x11, 0x22, 0x33])
        XCTAssertEqual(
            FLVPacketParser.parseVideo(codedX),
            .codedFrame(codec: .h264, isKeyframe: true, ctsMs: 0, payload: Data([0x11, 0x22, 0x33]))
        )

        // SequenceEnd (packetType 2) must be ignored cleanly.
        let seqEnd = Data([0x92, 0x68, 0x76, 0x63, 0x31])
        XCTAssertNil(FLVPacketParser.parseVideo(seqEnd))
    }

    func testTimestampNormalizerHandlesWraparoundDiscontinuityAndSplice() {
        var norm = FLVTimestampNormalizer()
        let beforeWrap = norm.normalize(0xfffffff0)
        let afterWrap = norm.normalize(0x00000010)
        XCTAssertEqual(afterWrap - beforeWrap, 32)

        // Large jump (> 10s) re-bases smoothly by 16ms instead of jumping by hours.
        let jumped = norm.normalize(60_000)
        XCTAssertEqual(jumped - afterWrap, 16)

        // Explicit splice anchors seamlessly onto the desired monotonic timeline.
        norm.beginSplice(nextAnchorMs: jumped + 33)
        let splicedFirst = norm.normalize(500)
        let splicedSecond = norm.normalize(533)
        XCTAssertEqual(splicedFirst, jumped + 33)
        XCTAssertEqual(splicedSecond, jumped + 66)
    }

    func testTimestampNormalizerAudioCannotCorruptVideoTimeline() {
        var norm = FLVTimestampNormalizer()
        let v1 = norm.normalizeVideo(100_000)
        // Stray broken audio timestamp (0 or huge jump) must not alter video offset.
        let aBroken = norm.normalizeAudio(0)
        let v2 = norm.normalizeVideo(100_016)
        XCTAssertEqual(v1, 100_000)
        XCTAssertEqual(aBroken, 100_000)
        XCTAssertEqual(v2, 100_016)

        // Normal audio tag near video stays exact.
        XCTAssertEqual(norm.normalizeAudio(100_021), 100_021)

        // Stray zero video timestamp once timeline is established advances smoothly by 16ms.
        let vZero = norm.normalizeVideo(0)
        XCTAssertEqual(vZero, 100_032)
    }

    func testTimestampNormalizerClampsSmallBackwardDTSJitter() {
        var norm = FLVTimestampNormalizer()
        XCTAssertEqual(norm.normalizeVideo(1_000), 1_000)
        XCTAssertEqual(norm.normalizeVideo(1_033), 1_033)
        XCTAssertEqual(norm.normalizeVideo(1_032), 1_033)
        XCTAssertEqual(norm.normalizeVideo(1_066), 1_066)
    }

    func testByteBufferPopNextTagParsesIdenticalTagsWithoutIntermediateCopy() throws {
        let videoPayload = Data([0x17, 0x01, 0x00, 0x00, 0x20, 0xaa, 0xbb, 0xcc])
        let audioPayload = Data([0xaf, 0x01, 0x11, 0x22, 0x33, 0x44])
        var stream = makeFLVHeader()
        stream.append(makeFLVTag(type: 9, timestamp: 1_234, payload: videoPayload))
        stream.append(makeFLVTag(type: 8, timestamp: 0x01020304, payload: audioPayload))

        var buffer = FLVByteBuffer()
        var headerParsed = false
        var streamedTags: [(UInt8, UInt32, Data)] = []
        var parsedVideo: FLVVideoPacket?
        var parsedAudio: FLVAudioPacket?

        for byte in stream {
            buffer.append(Data([byte]))
            if !headerParsed {
                headerParsed = try buffer.popFLVHeader()
            }
            if headerParsed {
                while buffer.popNextTag({ type, timestamp, payload in
                    streamedTags.append((type, timestamp, Data(payload)))
                    if type == 9 {
                        parsedVideo = FLVPacketParser.parseVideo(payload)
                    } else if type == 8 {
                        parsedAudio = FLVPacketParser.parseAudio(payload)
                    }
                    return true
                }) != nil {}
            }
        }

        XCTAssertTrue(headerParsed)
        XCTAssertEqual(streamedTags.count, 2)
        XCTAssertEqual(streamedTags[0].0, 9)
        XCTAssertEqual(streamedTags[0].1, 1_234)
        XCTAssertEqual(streamedTags[0].2, videoPayload)
        XCTAssertEqual(streamedTags[1].0, 8)
        XCTAssertEqual(streamedTags[1].1, 0x01020304)
        XCTAssertEqual(streamedTags[1].2, audioPayload)
        XCTAssertEqual(parsedVideo, FLVPacketParser.parseVideo(videoPayload))
        XCTAssertEqual(parsedAudio, FLVPacketParser.parseAudio(audioPayload))
        XCTAssertEqual(buffer.readableCount, 0)
        XCTAssertEqual(buffer.readOffset, 0)
    }

    private func makeFLVHeader() -> Data {
        Data([0x46, 0x4c, 0x56, 0x01, 0x05, 0x00, 0x00, 0x00, 0x09, 0x00, 0x00, 0x00, 0x00])
    }

    private func makeFLVTag(type: UInt8, timestamp: UInt32, payload: Data) -> Data {
        let size = payload.count
        var data = Data()
        data.append(type)
        data.append(UInt8((size >> 16) & 0xff))
        data.append(UInt8((size >> 8) & 0xff))
        data.append(UInt8(size & 0xff))
        data.append(UInt8((timestamp >> 16) & 0xff))
        data.append(UInt8((timestamp >> 8) & 0xff))
        data.append(UInt8(timestamp & 0xff))
        data.append(UInt8((timestamp >> 24) & 0xff))
        data.append(contentsOf: [0x00, 0x00, 0x00]) // StreamID
        data.append(payload)
        let prevSize = UInt32(11 + size)
        data.append(UInt8((prevSize >> 24) & 0xff))
        data.append(UInt8((prevSize >> 16) & 0xff))
        data.append(UInt8((prevSize >> 8) & 0xff))
        data.append(UInt8(prevSize & 0xff))
        return data
    }
}

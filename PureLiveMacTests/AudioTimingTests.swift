import CoreMedia
import XCTest
@testable import PureLiveMac

final class AudioTimingTests: XCTestCase {
    func testParsesBilibiliAACConfigAs48kHzStereo() throws {
        let config = try AACAudioConfig.parse(Data([0x11, 0x90]))
        XCTAssertEqual(config.sampleRate, 48_000)
        XCTAssertEqual(config.channels, 2)
        XCTAssertEqual(config.framesPerPacket, 1_024)
    }

    func testParsesDouyuAACConfigWithoutTurningOnSBR() throws {
        let config = try AACAudioConfig.parse(Data([0x12, 0x10, 0x56, 0xe5, 0x00]))
        XCTAssertEqual(config.sampleRate, 44_100)
        XCTAssertEqual(config.channels, 2)
        XCTAssertEqual(config.framesPerPacket, 1_024)
    }

    func testSampleClockKeeps48kHzFramesContiguousDespiteMillisecondFLVTimestamps() {
        var clock = AACSampleClock(sampleRate: 48_000, framesPerPacket: 1_024)
        assertContiguous(clock: &clock, timestamps: [0, 21, 43, 64, 85, 107, 128, 149, 171], frames: 1_024, sampleRate: 48_000)
    }

    func testSampleClockKeeps44kHzFramesContiguousDespiteMillisecondFLVTimestamps() {
        var clock = AACSampleClock(sampleRate: 44_100, framesPerPacket: 1_024)
        assertContiguous(clock: &clock, timestamps: [0, 23, 46, 70, 93, 116, 139, 163], frames: 1_024, sampleRate: 44_100)
    }

    func testSampleClockReanchorsAfterARealDiscontinuity() {
        var clock = AACSampleClock(sampleRate: 48_000, framesPerPacket: 1_024)
        _ = clock.presentationTime(containerPTS: .zero)
        clock.advance()
        let jumped = clock.presentationTime(containerPTS: CMTime(value: 800, timescale: 1_000))
        XCTAssertEqual(CMTimeGetSeconds(jumped), 0.8, accuracy: 0.000_1)
    }

    func testLiveEdgeTrimKeepsCodecConfigAndStartsAtNewestKeyframe() {
        let tags = [
            videoConfig(ts: 0),
            audioConfig(ts: 0),
            videoKeyframe(ts: 0),
            videoDelta(ts: 33),
            audioFrame(ts: 40),
            videoKeyframe(ts: 2_000),
            videoDelta(ts: 2_033),
            audioFrame(ts: 2_040),
        ]
        let trimmed = LiveEdgeGovernor.trimToLiveEdge(tags)
        XCTAssertEqual(trimmed.map(\.timestamp), [0, 0, 2_000, 2_033, 2_040])
        XCTAssertTrue(LiveEdgeGovernor.isVideoKeyframe(trimmed[2]))
        XCTAssertEqual(trimmed[0].payload[trimmed[0].payload.startIndex + 1], 0)
        XCTAssertEqual(trimmed[1].payload[trimmed[1].payload.startIndex + 1], 0)
    }

    func testLiveEdgeGovernorHoldsTheConnectBurstThenEmitsTheLiveKeyframe() {
        var governor = LiveEdgeGovernor()
        let start = 100.0
        var emitted: [FLVTag] = []
        emitted += governor.ingest([videoConfig(ts: 0), audioConfig(ts: 0), videoKeyframe(ts: 0)], now: start)
        emitted += governor.ingest([videoDelta(ts: 33), videoKeyframe(ts: 1_000), videoDelta(ts: 1_033)], now: start + 0.05)
        emitted += governor.ingest([videoKeyframe(ts: 2_000), audioFrame(ts: 2_010)], now: start + 0.10)
        XCTAssertTrue(emitted.isEmpty, "开播瞬间的缓存片段不能按旧时间轴直接播出去")
        emitted += governor.flushIfDue(now: start + LiveEdgeGovernor.maxCatchUpSeconds)
        XCTAssertEqual(emitted.last?.timestamp, 2_010)
        XCTAssertTrue(emitted.contains(where: LiveEdgeGovernor.isVideoKeyframe))
        XCTAssertEqual(emitted.first(where: LiveEdgeGovernor.isVideoKeyframe)?.timestamp, 2_000)
    }

    private func videoConfig(ts: Int) -> FLVTag {
        FLVTag(type: 9, timestamp: ts, payload: Data([0x17, 0x00, 0x00, 0x00, 0x00]))
    }

    private func videoKeyframe(ts: Int) -> FLVTag {
        FLVTag(type: 9, timestamp: ts, payload: Data([0x17, 0x01, 0x00, 0x00, 0x00, 0x00]))
    }

    private func videoDelta(ts: Int) -> FLVTag {
        FLVTag(type: 9, timestamp: ts, payload: Data([0x27, 0x01, 0x00, 0x00, 0x00, 0x00]))
    }

    private func audioConfig(ts: Int) -> FLVTag {
        FLVTag(type: 8, timestamp: ts, payload: Data([0xAF, 0x00, 0x11, 0x90]))
    }

    private func audioFrame(ts: Int) -> FLVTag {
        FLVTag(type: 8, timestamp: ts, payload: Data([0xAF, 0x01, 0x00]))
    }

    private func assertContiguous(clock: inout AACSampleClock, timestamps: [Int], frames: Int32, sampleRate: Int32) {
        var previousEnd: CMTime?
        for timestamp in timestamps {
            let pts = clock.presentationTime(containerPTS: CMTime(value: CMTimeValue(timestamp), timescale: 1_000))
            if let previousEnd {
                XCTAssertEqual(CMTimeCompare(pts, previousEnd), 0, "音频帧必须首尾相接，不能留下 FLV 毫秒误差")
            }
            previousEnd = CMTimeAdd(pts, CMTime(value: CMTimeValue(frames), timescale: sampleRate))
            clock.advance()
        }
    }
}

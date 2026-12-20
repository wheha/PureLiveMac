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

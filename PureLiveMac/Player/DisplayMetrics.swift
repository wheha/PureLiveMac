import Foundation

enum DisplayPath: String {
    case sampleBuffer
    case metal

    static var current: DisplayPath {
        let args = ProcessInfo.processInfo.arguments
        if args.contains("--display=metal") { return .metal }
        if ProcessInfo.processInfo.environment["PURELIVE_DISPLAY"] == "metal" { return .metal }
        return .sampleBuffer
    }

    var label: String {
        switch self {
        case .sampleBuffer: return "AVSampleBufferDisplayLayer"
        case .metal: return "Metal"
        }
    }
}

/// Playback measurements written to Caches so a sandboxed run can still be read.
final class DisplayMetrics {
    private(set) var path = DisplayPath.current
    private(set) var playStartedAt = Date()
    private(set) var firstFrameAt: Date?
    private(set) var droppedFrames = 0
    private(set) var totalFrames = 0
    private(set) var presentedFrames = 0
    private(set) var corruptedFrames = 0
    private(set) var accumulatedDelay: TimeInterval = 0
    private(set) var codec = ""
    private var writeTask: Task<Void, Never>?

    var timeToFirstFrameMs: Int? {
        guard let firstFrameAt else { return nil }
        return Int((firstFrameAt.timeIntervalSince(playStartedAt) * 1000).rounded())
    }

    func reset(path: DisplayPath) {
        writeTask?.cancel()
        self.path = path
        playStartedAt = Date()
        firstFrameAt = nil
        droppedFrames = 0
        totalFrames = 0
        presentedFrames = 0
        corruptedFrames = 0
        accumulatedDelay = 0
        codec = ""
        persist()
    }

    func noteCodec(_ codec: String) {
        self.codec = codec
        persist()
    }

    func noteFirstFrame() {
        guard firstFrameAt == nil else { return }
        firstFrameAt = Date()
        persist()
        startPeriodicWrites()
    }

    func noteMetalDecode() {
        totalFrames += 1
    }

    func noteMetalDrop() {
        droppedFrames += 1
    }

    func noteMetalPresent() {
        presentedFrames += 1
        if presentedFrames == 1 || presentedFrames % 30 == 0 {
            persist()
        }
    }

    func applyPerformance(total: Int, dropped: Int, corrupted: Int, delay: TimeInterval) {
        totalFrames = total
        droppedFrames = dropped
        corruptedFrames = corrupted
        accumulatedDelay = delay
        persist()
    }

    func snapshotLine() -> String {
        var parts = [codec.isEmpty ? path.label : codec]
        if let ms = timeToFirstFrameMs {
            parts.append("首帧 \(ms) ms")
        }
        parts.append("丢帧 \(droppedFrames)")
        if path == .metal {
            parts.append("上屏 \(presentedFrames)/\(totalFrames)")
        }
        return parts.joined(separator: " · ")
    }

    func persist() {
        let payload: [String: Any] = [
            "path": path.rawValue,
            "codec": codec,
            "timeToFirstFrameMs": timeToFirstFrameMs as Any,
            "droppedFrames": droppedFrames,
            "totalFrames": totalFrames,
            "presentedFrames": presentedFrames,
            "corruptedFrames": corruptedFrames,
            "accumulatedDelay": accumulatedDelay,
            "updatedAt": ISO8601DateFormatter().string(from: Date()),
        ]
        guard JSONSerialization.isValidJSONObject(payload),
              let data = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys])
        else { return }
        try? data.write(to: Self.fileURL, options: .atomic)
    }

    func stop() {
        writeTask?.cancel()
        writeTask = nil
        persist()
    }

    static var fileURL: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("purelive-display-metrics.json")
    }

    private func startPeriodicWrites() {
        writeTask?.cancel()
        writeTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                self?.persist()
            }
        }
    }
}

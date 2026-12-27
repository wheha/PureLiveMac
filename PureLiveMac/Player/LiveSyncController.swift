import CoreMedia
import Foundation

/// Deterministic live-edge buffer controller.
/// Keeps playback strictly locked at 1.00× (zero VSync judder and zero audio resampling),
/// dynamically adapts its DTS buffer floor to observed B-frame CTS depth and burst gaps,
/// and relies on pre-buffered atomic keyframe snaps when live lag exceeds the dynamic GOP-aware limit.
struct LiveSyncController {
    struct Config: Equatable {
        let targetBuffer: Double
        let maxAdaptiveTarget: Double
        let snapThreshold: Double
        let primingMinMediaSeconds: Double
        let primingMaxWallSeconds: Double
        let burstGapSeconds: Double

        static func forProfile(_ profile: LatencyProfile) -> Config {
            switch profile {
            case .ultraLow:
                return Config(
                    targetBuffer: 0.55,
                    maxAdaptiveTarget: 1.60,
                    snapThreshold: 2.80,
                    primingMinMediaSeconds: 0.50,
                    primingMaxWallSeconds: 0.90,
                    burstGapSeconds: 0.12
                )
            case .balanced:
                return Config(
                    targetBuffer: 0.85,
                    maxAdaptiveTarget: 2.20,
                    snapThreshold: 3.60,
                    primingMinMediaSeconds: 0.75,
                    primingMaxWallSeconds: 1.15,
                    burstGapSeconds: 0.12
                )
            case .smooth:
                return Config(
                    targetBuffer: 1.35,
                    maxAdaptiveTarget: 3.00,
                    snapThreshold: 4.80,
                    primingMinMediaSeconds: 1.15,
                    primingMaxWallSeconds: 1.50,
                    burstGapSeconds: 0.14
                )
            }
        }
    }

    enum SyncAction: Equatable {
        case keep
        case resume
        case rebufferingPause
        case beginLiveSnap
    }

    private(set) var profile: LatencyProfile
    private(set) var config: Config
    private(set) var effectiveTarget: Double
    private(set) var isRebuffering = false
    private(set) var isSnapping = false

    private(set) var maxObservedCTSSec: Double = 0
    private(set) var observedBurstGapSec: Double = 0
    private(set) var observedGOPSeconds: Double = 2.0

    private var lowBufferSince: TimeInterval?
    private var lastAdaptationAt: TimeInterval?
    private var lastUnderrunAt: TimeInterval?
    private var lastSnapAt: TimeInterval?
    private var lastBurstPeakAt: TimeInterval?
    private var lowTroughTimestamps: [TimeInterval] = []

    var requiredFloor: Double {
        let ctsMargin = min(maxObservedCTSSec * 0.50, 0.35)
        let burstFloor = observedBurstGapSec > 0.18 ? (observedBurstGapSec + ctsMargin + 0.25) : 0
        let ctsOnlyFloor = maxObservedCTSSec > 0.20 ? (maxObservedCTSSec * 0.50 + 0.55) : 0
        return min(config.maxAdaptiveTarget, max(config.targetBuffer, max(burstFloor, ctsOnlyFloor)))
    }

    var snapLimit: Double {
        let adaptiveOffset = max(0, effectiveTarget - config.targetBuffer)
        return max(config.snapThreshold + adaptiveOffset, observedGOPSeconds + effectiveTarget + 0.80)
    }

    init(profile: LatencyProfile = .ultraLow) {
        self.profile = profile
        let cfg = Config.forProfile(profile)
        self.config = cfg
        self.effectiveTarget = cfg.targetBuffer
    }

    mutating func updateProfile(_ profile: LatencyProfile) {
        self.profile = profile
        let cfg = Config.forProfile(profile)
        self.config = cfg
        self.effectiveTarget = min(max(effectiveTarget, cfg.targetBuffer), cfg.maxAdaptiveTarget)
    }

    mutating func reset(now: TimeInterval = 0) {
        effectiveTarget = config.targetBuffer
        isRebuffering = false
        isSnapping = false
        maxObservedCTSSec = 0
        observedBurstGapSec = 0
        observedGOPSeconds = 2.0
        lowBufferSince = nil
        lastUnderrunAt = nil
        lastSnapAt = nil
        lastBurstPeakAt = nil
        lowTroughTimestamps.removeAll(keepingCapacity: true)
        lastAdaptationAt = now > 0 ? now : nil
    }

    mutating func recordStreamMetrics(
        maxCTSSec: Double? = nil,
        gopSeconds: Double? = nil,
        burstGapSec: Double? = nil,
        now: TimeInterval
    ) {
        if let cts = maxCTSSec {
            maxObservedCTSSec = max(maxObservedCTSSec, min(max(cts, 0), 1.5))
        }
        if let gop = gopSeconds, (0.5...10.0).contains(gop) {
            observedGOPSeconds = max(observedGOPSeconds * 0.85, min(gop, 6.0))
        }
        if let gap = burstGapSec, gap > 0.08 {
            let clampedGap = min(gap, 1.20)
            if clampedGap >= observedBurstGapSec {
                observedBurstGapSec = clampedGap
                lastBurstPeakAt = now
            } else if now - (lastBurstPeakAt ?? now) >= 20.0 {
                observedBurstGapSec = max(clampedGap, observedBurstGapSec - 0.05)
                lastBurstPeakAt = now
            }
        }
    }

    /// Detects DTS buffer troughs observed right as a delayed burst chunk arrives.
    mutating func recordPreChunkTrough(safeBufferedSeconds: Double, now: TimeInterval) -> SyncAction {
        if isRebuffering { return .keep }
        if safeBufferedSeconds > 0.04 { return .keep }

        lowTroughTimestamps.removeAll { now - $0 > 10.0 }
        lowTroughTimestamps.append(now)

        if safeBufferedSeconds <= 0.0 || lowTroughTimestamps.count >= 2 {
            effectiveTarget = min(config.maxAdaptiveTarget, max(effectiveTarget + 0.25, requiredFloor + 0.15))
            lowTroughTimestamps.removeAll()
            isRebuffering = true
            isSnapping = false
            lowBufferSince = nil
            lastUnderrunAt = now
            lastAdaptationAt = now
            return .rebufferingPause
        }

        effectiveTarget = min(config.maxAdaptiveTarget, max(effectiveTarget, requiredFloor))
        return .keep
    }

    /// Evaluates total safe DTS-based buffered media duration and returns the action.
    /// Playback rate is intentionally locked at 1.00× in steady state for tear-free VSync.
    mutating func evaluate(bufferedSeconds buffered: Double, now: TimeInterval) -> SyncAction {
        let clampedBuffer = max(0, buffered)
        let currentSnapLimit = snapLimit

        if isRebuffering {
            let resumeLevel = max(effectiveTarget, requiredFloor)
            if clampedBuffer >= resumeLevel {
                isRebuffering = false
                lowBufferSince = nil
                lastAdaptationAt = now
                return .resume
            }
            return .keep
        }

        // Sustained underrun check.
        if clampedBuffer < 0.025 {
            if let since = lowBufferSince {
                if now - since >= 0.30 {
                    isRebuffering = true
                    isSnapping = false
                    lowBufferSince = nil
                    lastUnderrunAt = now
                    lastAdaptationAt = now
                    effectiveTarget = min(config.maxAdaptiveTarget, max(effectiveTarget + 0.20, requiredFloor + 0.10))
                    return .rebufferingPause
                }
            } else {
                lowBufferSince = now
            }
            return .keep
        } else {
            lowBufferSince = nil
        }

        // Gently decay adaptive target back toward requiredFloor after 30s of clean playback.
        let floor = requiredFloor
        if effectiveTarget > floor {
            let baseline = lastAdaptationAt ?? lastUnderrunAt ?? now
            if lastAdaptationAt == nil {
                lastAdaptationAt = baseline
            } else if now - baseline >= 30.0 {
                effectiveTarget = max(floor, effectiveTarget - 0.05)
                lastAdaptationAt = now
            }
        }

        // Avoid rapid repeated snaps within 15 seconds.
        let snapCooldownOK = lastSnapAt.map { now - $0 >= 15.0 } ?? true
        if !isSnapping && snapCooldownOK && clampedBuffer > currentSnapLimit {
            isSnapping = true
            return .beginLiveSnap
        }

        return .keep
    }

    mutating func acknowledgeSnap(now: TimeInterval) {
        isRebuffering = false
        isSnapping = false
        lowBufferSince = nil
        lastSnapAt = now
        lastAdaptationAt = now
    }

    mutating func cancelSnap() {
        isSnapping = false
    }
}

/// Buffers demuxed frames during initial stream startup so historical CDN GOP
/// bursts can be trimmed cleanly while preserving full DTS-measured B-frame reorder depth.
struct LivePrimingBuffer<Packet> {
    struct Entry {
        let packet: Packet
        let dtsMs: Int64
        let ptsMs: Int64
        let isVideo: Bool
        let isKeyframe: Bool
    }

    private(set) var entries: [Entry] = []
    private(set) var startedAt: TimeInterval?
    private(set) var lastVideoArrivedAt: TimeInterval?
    private var keyframeAnchors: [(dtsMs: Int64, ptsMs: Int64)] = []
    private(set) var latestVideoDTSMs: Int64?
    private(set) var latestVideoPTSMs: Int64?
    private(set) var maxObservedCTSMs: Int64 = 0
    private(set) var minObservedCTSMs: Int64 = 0
    private(set) var observedGOPSeconds: Double?
    private var trimmedFramesCount = 0

    var hasKeyframe: Bool {
        !keyframeAnchors.isEmpty
    }

    var latestKeyframePTSMs: Int64? {
        keyframeAnchors.last?.ptsMs
    }

    private func safeSpanSeconds(from anchor: (dtsMs: Int64, ptsMs: Int64)) -> Double {
        guard let latestDTS = latestVideoDTSMs else { return 0 }
        let safeFrontierMs = latestDTS + min(0, minObservedCTSMs)
        return max(0, Double(safeFrontierMs - anchor.ptsMs) / 1000.0)
    }

    var bufferedVideoSeconds: Double {
        keyframeAnchors.last.map { safeSpanSeconds(from: $0) } ?? 0
    }

    func requiredStartSeconds(config: LiveSyncController.Config) -> Double {
        let ctsSec = Double(maxObservedCTSMs) / 1000.0
        let ctsFloor = ctsSec > 0.15 ? min(ctsSec + 0.40, 1.25) : 0
        return max(config.primingMinMediaSeconds, ctsFloor)
    }

    mutating func reset() {
        entries.removeAll(keepingCapacity: true)
        startedAt = nil
        lastVideoArrivedAt = nil
        keyframeAnchors.removeAll(keepingCapacity: true)
        latestVideoDTSMs = nil
        latestVideoPTSMs = nil
        maxObservedCTSMs = 0
        minObservedCTSMs = 0
        observedGOPSeconds = nil
        trimmedFramesCount = 0
    }

    mutating func append(
        packet: Packet,
        dtsMs: Int64,
        ptsMs: Int64,
        isVideo: Bool,
        isKeyframe: Bool,
        now: TimeInterval,
        config: LiveSyncController.Config
    ) {
        if startedAt == nil {
            startedAt = now
        }
        if isVideo {
            lastVideoArrivedAt = now
            let rawCTS = ptsMs - dtsMs
            let clampedCTS = min(max(rawCTS, -2_000), 2_000)
            maxObservedCTSMs = max(maxObservedCTSMs, clampedCTS)
            minObservedCTSMs = min(minObservedCTSMs, clampedCTS)
            latestVideoDTSMs = max(latestVideoDTSMs ?? dtsMs, dtsMs)
            latestVideoPTSMs = max(latestVideoPTSMs ?? ptsMs, ptsMs)

            if isKeyframe {
                if let prev = keyframeAnchors.last, dtsMs > prev.dtsMs {
                    let gop = Double(dtsMs - prev.dtsMs) / 1000.0
                    if (0.5...10.0).contains(gop) {
                        observedGOPSeconds = max(observedGOPSeconds ?? gop, gop)
                    }
                }
                keyframeAnchors.append((dtsMs: dtsMs, ptsMs: ptsMs))
                if keyframeAnchors.count == 1 {
                    let before = entries.count
                    entries.removeAll { entry in
                        entry.isVideo || entry.ptsMs < ptsMs - 40
                    }
                    trimmedFramesCount += max(before - entries.count, 0)
                } else {
                    while keyframeAnchors.count > 2 {
                        keyframeAnchors.removeFirst()
                        if let keptAnchor = keyframeAnchors.first {
                            trimEntries(startingAt: keptAnchor)
                        }
                    }
                }
            }
        }

        if keyframeAnchors.isEmpty {
            if isVideo { return }
            entries.append(Entry(packet: packet, dtsMs: dtsMs, ptsMs: ptsMs, isVideo: isVideo, isKeyframe: isKeyframe))
            if entries.count > 120 {
                entries.removeFirst(entries.count - 120)
            }
            return
        }

        if !isVideo, let firstAnchor = keyframeAnchors.first, ptsMs < firstAnchor.ptsMs - 80 {
            return
        }

        entries.append(Entry(packet: packet, dtsMs: dtsMs, ptsMs: ptsMs, isVideo: isVideo, isKeyframe: isKeyframe))
    }

    func shouldRelease(now: TimeInterval, config: LiveSyncController.Config) -> Bool {
        guard let latest = keyframeAnchors.last, let startedAt else { return false }
        let elapsed = now - startedAt
        let span = safeSpanSeconds(from: latest)
        let required = requiredStartSeconds(config: config)
        let maxWall = min(2.60, max(config.primingMaxWallSeconds, required + 0.70))

        if span >= required && elapsed >= 0.18 {
            return true
        }
        if let lastVideoArrivedAt,
           now - lastVideoArrivedAt >= config.burstGapSeconds,
           span >= required * 0.90,
           elapsed >= 0.25 {
            return true
        }
        if elapsed >= maxWall {
            return true
        }
        return false
    }

    mutating func drain(config: LiveSyncController.Config) -> (
        entries: [Entry],
        startPTSMs: Int64,
        startDTSMs: Int64,
        spanSeconds: Double,
        maxCTSMs: Int64,
        minCTSMs: Int64,
        observedGOPSeconds: Double?
    ) {
        guard var chosen = keyframeAnchors.last else {
            let out = entries
            let maxCTS = maxObservedCTSMs
            let minCTS = minObservedCTSMs
            let gop = observedGOPSeconds
            reset()
            return (out, 0, 0, 0, maxCTS, minCTS, gop)
        }

        if keyframeAnchors.count >= 2 {
            let latestSpan = safeSpanSeconds(from: chosen)
            let prev = keyframeAnchors[keyframeAnchors.count - 2]
            let prevSpan = safeSpanSeconds(from: prev)
            if latestSpan < min(requiredStartSeconds(config: config), 0.55) && prevSpan <= 3.50 && prevSpan > latestSpan {
                chosen = prev
            }
        }

        let filtered = filteredEntries(startingAt: chosen)
        let span = safeSpanSeconds(from: chosen)
        let maxCTS = maxObservedCTSMs
        let minCTS = minObservedCTSMs
        let gop = observedGOPSeconds
        reset()
        return (filtered, chosen.ptsMs, chosen.dtsMs, span, maxCTS, minCTS, gop)
    }

    private mutating func trimEntries(startingAt anchor: (dtsMs: Int64, ptsMs: Int64)) {
        let before = entries.count
        entries = filteredEntries(startingAt: anchor)
        trimmedFramesCount += max(before - entries.count, 0)
    }

    private func filteredEntries(startingAt anchor: (dtsMs: Int64, ptsMs: Int64)) -> [Entry] {
        guard let kfIndex = entries.lastIndex(where: { $0.isVideo && $0.isKeyframe && $0.dtsMs == anchor.dtsMs }) else {
            return entries.filter { entry in
                if entry.isVideo {
                    return entry.dtsMs >= anchor.dtsMs
                } else {
                    return entry.ptsMs >= anchor.ptsMs - 40
                }
            }
        }
        var result: [Entry] = []
        result.reserveCapacity(entries.count)
        for (index, entry) in entries.enumerated() {
            if entry.isVideo {
                if index >= kfIndex {
                    result.append(entry)
                }
            } else if entry.ptsMs >= anchor.ptsMs - 40 {
                result.append(entry)
            }
        }
        return result
    }
}

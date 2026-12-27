import CoreMedia
import Foundation

/// Deterministic live-edge buffer & rate control state machine.
/// Keeps latency tight by trimming initial CDN GOP bursts and applying
/// imperceptible pitch-preserved catch-up rates when buffered lag grows.
struct LiveSyncController {
    struct Config: Equatable {
        let baseTarget: Double
        let maxAdaptiveTarget: Double
        let deadbandLow: Double
        let deadbandHigh: Double
        let mildCatchupThreshold: Double
        let fastCatchupThreshold: Double
        let hardJumpThreshold: Double
        let primingMaxWallSeconds: Double
        let primingMinMediaSeconds: Double
        let burstGapSeconds: Double

        static func forProfile(_ profile: LatencyProfile) -> Config {
            switch profile {
            case .ultraLow:
                return Config(
                    baseTarget: 0.40,
                    maxAdaptiveTarget: 0.85,
                    deadbandLow: 0.14,
                    deadbandHigh: 0.25,
                    mildCatchupThreshold: 0.65,
                    fastCatchupThreshold: 1.35,
                    hardJumpThreshold: 2.60,
                    primingMaxWallSeconds: 0.45,
                    primingMinMediaSeconds: 0.22,
                    burstGapSeconds: 0.055
                )
            case .balanced:
                return Config(
                    baseTarget: 0.75,
                    maxAdaptiveTarget: 1.30,
                    deadbandLow: 0.18,
                    deadbandHigh: 0.30,
                    mildCatchupThreshold: 1.15,
                    fastCatchupThreshold: 2.00,
                    hardJumpThreshold: 3.50,
                    primingMaxWallSeconds: 0.60,
                    primingMinMediaSeconds: 0.35,
                    burstGapSeconds: 0.055
                )
            case .smooth:
                return Config(
                    baseTarget: 1.30,
                    maxAdaptiveTarget: 2.00,
                    deadbandLow: 0.22,
                    deadbandHigh: 0.38,
                    mildCatchupThreshold: 1.90,
                    fastCatchupThreshold: 2.80,
                    hardJumpThreshold: 5.00,
                    primingMaxWallSeconds: 0.85,
                    primingMinMediaSeconds: 0.60,
                    burstGapSeconds: 0.065
                )
            }
        }
    }

    enum SyncAction: Equatable {
        case keep
        case setRate(Float)
        case rebufferingPause
        case requestKeyframeJump
    }

    private(set) var profile: LatencyProfile
    private(set) var config: Config
    private(set) var effectiveTarget: Double
    private(set) var currentRate: Float = 1.0
    private(set) var isRebuffering = false
    private(set) var isCatchingUp = false

    private var lowBufferSince: TimeInterval?
    private var lastAdaptationAt: TimeInterval?
    private var lastUnderrunAt: TimeInterval?

    init(profile: LatencyProfile = .ultraLow) {
        self.profile = profile
        let cfg = Config.forProfile(profile)
        self.config = cfg
        self.effectiveTarget = cfg.baseTarget
    }

    mutating func updateProfile(_ profile: LatencyProfile) {
        self.profile = profile
        let cfg = Config.forProfile(profile)
        self.config = cfg
        self.effectiveTarget = min(max(effectiveTarget, cfg.baseTarget), cfg.maxAdaptiveTarget)
    }

    mutating func reset(now: TimeInterval = 0) {
        effectiveTarget = config.baseTarget
        currentRate = 1.0
        isRebuffering = false
        isCatchingUp = false
        lowBufferSince = nil
        lastUnderrunAt = nil
        lastAdaptationAt = now > 0 ? now : nil
    }

    /// Chooses the initial playback rate right after releasing the priming buffer.
    mutating func startRate(forBufferedSeconds buffered: Double, now: TimeInterval) -> Float {
        isRebuffering = false
        lowBufferSince = nil
        lastAdaptationAt = now
        let adaptiveOffset = max(0, effectiveTarget - config.baseTarget)
        if buffered > config.fastCatchupThreshold + adaptiveOffset {
            currentRate = 1.12
            isCatchingUp = true
        } else if buffered > config.mildCatchupThreshold + adaptiveOffset {
            currentRate = 1.05
            isCatchingUp = true
        } else {
            currentRate = 1.0
            isCatchingUp = false
        }
        return currentRate
    }

    /// Evaluates steady-state live buffer health and returns the desired transport action.
    mutating func evaluate(bufferedSeconds buffered: Double, now: TimeInterval) -> SyncAction {
        let clampedBuffer = max(0, buffered)
        let adaptiveOffset = max(0, effectiveTarget - config.baseTarget)
        let mildThreshold = config.mildCatchupThreshold + adaptiveOffset
        let fastThreshold = config.fastCatchupThreshold + adaptiveOffset
        let hardThreshold = config.hardJumpThreshold + adaptiveOffset

        // Rebuffer recovery path.
        if isRebuffering {
            let resumeLevel = min(effectiveTarget, max(0.32, config.baseTarget))
            if clampedBuffer >= resumeLevel {
                isRebuffering = false
                lowBufferSince = nil
                lastAdaptationAt = now
                if clampedBuffer > fastThreshold {
                    currentRate = 1.12
                    isCatchingUp = true
                    return .setRate(1.12)
                }
                if clampedBuffer > mildThreshold {
                    currentRate = 1.05
                    isCatchingUp = true
                    return .setRate(1.05)
                }
                currentRate = 1.0
                isCatchingUp = false
                return .setRate(1.0)
            }
            return .keep
        }

        // Check for sustained underrun.
        if clampedBuffer < 0.05 {
            if let since = lowBufferSince {
                if now - since > 0.12 {
                    isRebuffering = true
                    isCatchingUp = false
                    currentRate = 0
                    lowBufferSince = nil
                    lastUnderrunAt = now
                    lastAdaptationAt = now
                    effectiveTarget = min(effectiveTarget + 0.15, config.maxAdaptiveTarget)
                    return .rebufferingPause
                }
            } else {
                lowBufferSince = now
            }
            return .keep
        } else {
            lowBufferSince = nil
        }

        // Decay adaptive target back toward baseTarget after 30s of clean playback.
        if effectiveTarget > config.baseTarget {
            let baseline = lastAdaptationAt ?? lastUnderrunAt ?? now
            if lastAdaptationAt == nil {
                lastAdaptationAt = baseline
            } else if now - baseline >= 30.0 {
                effectiveTarget = max(config.baseTarget, effectiveTarget - 0.05)
                lastAdaptationAt = now
            }
        }

        // Severe lag: snap straight to the next incoming video keyframe.
        if clampedBuffer > hardThreshold {
            currentRate = 1.0
            isCatchingUp = true
            return .requestKeyframeJump
        }

        // Catch-up with deadband hysteresis so steady-state stays locked at exact 1.00x.
        if isCatchingUp {
            if clampedBuffer <= effectiveTarget + 0.05 {
                isCatchingUp = false
                if currentRate != 1.0 {
                    currentRate = 1.0
                    return .setRate(1.0)
                }
                return .keep
            }
            let desired: Float = clampedBuffer > fastThreshold ? 1.12 : 1.05
            if desired != currentRate {
                currentRate = desired
                return .setRate(desired)
            }
            return .keep
        } else {
            if clampedBuffer > max(effectiveTarget + config.deadbandHigh, mildThreshold) {
                isCatchingUp = true
                let desired: Float = clampedBuffer > fastThreshold ? 1.12 : 1.05
                if desired != currentRate {
                    currentRate = desired
                    return .setRate(desired)
                }
            }
            return .keep
        }
    }

    mutating func acknowledgeJump(now: TimeInterval) {
        isRebuffering = false
        isCatchingUp = false
        currentRate = 1.0
        lowBufferSince = nil
        lastAdaptationAt = now
    }
}

/// Buffers demuxed frames during initial stream startup so historical CDN GOP
/// bursts can be trimmed right up to the freshest keyframe before rendering.
struct LivePrimingBuffer<Packet> {
    struct Entry {
        let packet: Packet
        let ptsMs: Int64
        let isVideo: Bool
        let isKeyframe: Bool
    }

    private(set) var entries: [Entry] = []
    private(set) var startedAt: TimeInterval?
    private(set) var lastVideoArrivedAt: TimeInterval?
    private(set) var latestKeyframePTSMs: Int64?
    private(set) var latestVideoPTSMs: Int64?
    private var trimmedFramesCount = 0

    var hasKeyframe: Bool {
        latestKeyframePTSMs != nil
    }

    var bufferedVideoSeconds: Double {
        guard let kf = latestKeyframePTSMs, let last = latestVideoPTSMs, last >= kf else {
            return 0
        }
        return Double(last - kf) / 1000.0
    }

    mutating func reset() {
        entries.removeAll(keepingCapacity: true)
        startedAt = nil
        lastVideoArrivedAt = nil
        latestKeyframePTSMs = nil
        latestVideoPTSMs = nil
        trimmedFramesCount = 0
    }

    /// Appends a packet and trims older GOPs when a newer keyframe arrives
    /// and the current span already satisfies `config.primingMinMediaSeconds`.
    mutating func append(
        packet: Packet,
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
            if let existing = latestVideoPTSMs {
                latestVideoPTSMs = max(existing, ptsMs)
            } else {
                latestVideoPTSMs = ptsMs
            }

            if isKeyframe {
                let currentSpan = bufferedVideoSeconds
                if latestKeyframePTSMs != nil && currentSpan >= config.primingMinMediaSeconds {
                    trimBefore(keyframePTSMs: ptsMs)
                }
                if latestKeyframePTSMs == nil {
                    trimBefore(keyframePTSMs: ptsMs)
                }
                latestKeyframePTSMs = ptsMs
                // Latest video frame after trim is at least this keyframe.
                latestVideoPTSMs = max(latestVideoPTSMs ?? ptsMs, ptsMs)
            }
        }

        // Discard leading non-keyframe video frames or ancient audio before any keyframe.
        if latestKeyframePTSMs == nil {
            if isVideo { return }
            entries.append(Entry(packet: packet, ptsMs: ptsMs, isVideo: isVideo, isKeyframe: isKeyframe))
            if entries.count > 120 {
                entries.removeFirst(entries.count - 120)
            }
            return
        }

        if let kf = latestKeyframePTSMs, !isVideo, ptsMs < kf - 80 {
            return
        }

        entries.append(Entry(packet: packet, ptsMs: ptsMs, isVideo: isVideo, isKeyframe: isKeyframe))
    }

    /// Determines whether the priming buffer has reached the freshest edge and can start playback.
    func shouldRelease(now: TimeInterval, config: LiveSyncController.Config) -> Bool {
        guard hasKeyframe, let startedAt else { return false }
        let elapsed = now - startedAt
        let span = bufferedVideoSeconds

        if let lastVideoArrivedAt, now - lastVideoArrivedAt >= config.burstGapSeconds, span >= 0.12 {
            return true
        }
        if span >= config.primingMinMediaSeconds && elapsed >= 0.18 {
            return true
        }
        if elapsed >= config.primingMaxWallSeconds {
            return true
        }
        return false
    }

    mutating func drain() -> (entries: [Entry], startPTSMs: Int64, spanSeconds: Double) {
        let start = latestKeyframePTSMs ?? entries.first(where: \.isVideo)?.ptsMs ?? 0
        let span = bufferedVideoSeconds
        let out = entries
        reset()
        return (out, start, span)
    }

    private mutating func trimBefore(keyframePTSMs: Int64) {
        let before = entries.count
        entries.removeAll { entry in
            if entry.isVideo {
                return entry.ptsMs < keyframePTSMs
            } else {
                // Keep a tiny audio pre-roll aligned to the keyframe for click-free start.
                return entry.ptsMs < keyframePTSMs - 40
            }
        }
        trimmedFramesCount += max(before - entries.count, 0)
    }
}

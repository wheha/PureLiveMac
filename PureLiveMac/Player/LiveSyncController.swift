import CoreMedia
import Foundation

/// Deterministic live-edge buffer controller.
/// Keeps playback strictly locked at 1.00× (zero VSync judder and zero audio resampling)
/// and relies on pre-buffered atomic keyframe snaps when live lag exceeds the profile limit.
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
                    targetBuffer: 0.45,
                    maxAdaptiveTarget: 0.90,
                    snapThreshold: 1.80,
                    primingMinMediaSeconds: 0.32,
                    primingMaxWallSeconds: 0.55,
                    burstGapSeconds: 0.06
                )
            case .balanced:
                return Config(
                    targetBuffer: 0.75,
                    maxAdaptiveTarget: 1.35,
                    snapThreshold: 2.60,
                    primingMinMediaSeconds: 0.45,
                    primingMaxWallSeconds: 0.70,
                    burstGapSeconds: 0.06
                )
            case .smooth:
                return Config(
                    targetBuffer: 1.25,
                    maxAdaptiveTarget: 2.00,
                    snapThreshold: 3.80,
                    primingMinMediaSeconds: 0.70,
                    primingMaxWallSeconds: 0.95,
                    burstGapSeconds: 0.07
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

    private var lowBufferSince: TimeInterval?
    private var lastAdaptationAt: TimeInterval?
    private var lastUnderrunAt: TimeInterval?
    private var lastSnapAt: TimeInterval?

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
        lowBufferSince = nil
        lastUnderrunAt = nil
        lastSnapAt = nil
        lastAdaptationAt = now > 0 ? now : nil
    }

    /// Evaluates total buffered media duration (queued + renderer) and returns the action.
    /// Playback rate is intentionally locked at 1.00× in steady state for tear-free VSync.
    mutating func evaluate(bufferedSeconds buffered: Double, now: TimeInterval) -> SyncAction {
        let clampedBuffer = max(0, buffered)
        let adaptiveOffset = max(0, effectiveTarget - config.targetBuffer)
        let snapLimit = config.snapThreshold + adaptiveOffset

        if isRebuffering {
            let resumeLevel = min(effectiveTarget, max(0.35, config.targetBuffer))
            if clampedBuffer >= resumeLevel {
                isRebuffering = false
                lowBufferSince = nil
                lastAdaptationAt = now
                return .resume
            }
            return .keep
        }

        // Sustained underrun check.
        if clampedBuffer < 0.06 {
            if let since = lowBufferSince {
                if now - since > 0.15 {
                    isRebuffering = true
                    isSnapping = false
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

        // Gently decay adaptive target back toward targetBuffer after 30s of clean playback.
        if effectiveTarget > config.targetBuffer {
            let baseline = lastAdaptationAt ?? lastUnderrunAt ?? now
            if lastAdaptationAt == nil {
                lastAdaptationAt = baseline
            } else if now - baseline >= 30.0 {
                effectiveTarget = max(config.targetBuffer, effectiveTarget - 0.05)
                lastAdaptationAt = now
            }
        }

        // Avoid rapid repeated snaps within 4 seconds.
        let snapCooldownOK = lastSnapAt.map { now - $0 >= 4.0 } ?? true
        if !isSnapping && snapCooldownOK && clampedBuffer > snapLimit {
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
/// bursts can be trimmed right up to the freshest keyframe with enough B-frame reorder depth.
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
            if isKeyframe {
                let currentSpan = bufferedVideoSeconds
                if latestKeyframePTSMs == nil {
                    trimBefore(keyframePTSMs: ptsMs)
                    latestKeyframePTSMs = ptsMs
                    latestVideoPTSMs = ptsMs
                } else if currentSpan >= config.primingMinMediaSeconds {
                    // Only advance to a newer keyframe when we already collected
                    // sufficient span; reset latestVideoPTSMs so stale PTS never leaks.
                    trimBefore(keyframePTSMs: ptsMs)
                    latestKeyframePTSMs = ptsMs
                    latestVideoPTSMs = ptsMs
                } else {
                    latestVideoPTSMs = max(latestVideoPTSMs ?? ptsMs, ptsMs)
                }
            } else if let existing = latestVideoPTSMs {
                latestVideoPTSMs = max(existing, ptsMs)
            } else {
                latestVideoPTSMs = ptsMs
            }
        }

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

    func shouldRelease(now: TimeInterval, config: LiveSyncController.Config) -> Bool {
        guard hasKeyframe, let startedAt else { return false }
        let elapsed = now - startedAt
        let span = bufferedVideoSeconds

        if let lastVideoArrivedAt,
           now - lastVideoArrivedAt >= config.burstGapSeconds,
           span >= min(0.28, config.primingMinMediaSeconds) {
            return true
        }
        if span >= config.primingMinMediaSeconds && elapsed >= 0.22 {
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
                return entry.ptsMs < keyframePTSMs - 40
            }
        }
        trimmedFramesCount += max(before - entries.count, 0)
    }
}

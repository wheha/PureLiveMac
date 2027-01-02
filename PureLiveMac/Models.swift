import Foundation

enum LivePlatform: String, Codable, CaseIterable, Identifiable {
    case bilibili
    case douyu
    case huya
    case douyin

    var id: String { rawValue }

    var title: String {
        switch self {
        case .bilibili: return "哔哩哔哩"
        case .douyu: return "斗鱼"
        case .huya: return "虎牙"
        case .douyin: return "抖音"
        }
    }

    /// Sidebar order from the approved browse mockup.
    static var sidebarOrder: [LivePlatform] { [.bilibili, .huya, .douyu, .douyin] }
}

enum AudienceMetricKind: String, Codable, Hashable, Sendable {
    case online
    case popularity
    case unknown

    var symbolName: String {
        switch self {
        case .online: return "person.2.fill"
        case .popularity: return "flame.fill"
        case .unknown: return "eye.fill"
        }
    }

    var playerSuffix: String {
        switch self {
        case .online: return "在线"
        case .popularity: return "热度"
        case .unknown: return "观看"
        }
    }
}

struct AudienceSnapshot: Equatable, Sendable {
    var text: String
    var metric: AudienceMetricKind
}

enum AudienceRefreshResult: Equatable, Sendable {
    case updated(AudienceSnapshot)
    case rateLimited
    case transientFailure
}

enum WatchingFormat {
    private static let noiseSuffixes = ["人在看", "人在线", "在线", "观看", "热度", "人气", "人"]

    static func text(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("看过") else { return "" }

        var cleaned = trimmed
        var stripped = true
        while stripped {
            stripped = false
            for suffix in noiseSuffixes where cleaned.hasSuffix(suffix) {
                cleaned = String(cleaned.dropLast(suffix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                stripped = true
            }
        }
        guard !cleaned.isEmpty else { return "" }

        if cleaned.contains("万") || cleaned.contains("亿") {
            return cleaned.contains(where: { $0.isASCII && $0.isNumber }) ? cleaned : ""
        }

        let normalized = cleaned
            .replacingOccurrences(of: ",", with: "")
            .replacingOccurrences(of: "，", with: "")
        guard let value = Double(normalized), value.isFinite, value > 0 else { return "" }

        if value >= 10_000 {
            let wan = value / 10_000
            if wan >= 100 {
                return String(format: "%.0f万", wan)
            }
            return String(format: "%.1f万", wan)
        }
        if value == floor(value) {
            return String(Int(value))
        }
        return cleaned
    }

    static func exactInteger(_ raw: String) -> Int? {
        let normalized = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ",", with: "")
            .replacingOccurrences(of: "，", with: "")
        guard !normalized.isEmpty,
              normalized.allSatisfy({ $0.isASCII && $0.isNumber }),
              let value = Int(normalized),
              value > 0 else {
            return nil
        }
        return value
    }

    static func groupedInteger(_ value: Int) -> String {
        let isNegative = value < 0
        let digits = Array(String(isNegative ? -value : value))
        var result = ""
        result.reserveCapacity(digits.count + digits.count / 3 + (isNegative ? 1 : 0))
        if isNegative {
            result.append("-")
        }
        for (index, ch) in digits.enumerated() {
            if index > 0 && (digits.count - index) % 3 == 0 {
                result.append(",")
            }
            result.append(ch)
        }
        return result
    }

    static func playerLabel(raw: String, metric: AudienceMetricKind) -> String {
        let formatted = text(raw)
        guard !formatted.isEmpty else { return "" }
        return "\(formatted) \(metric.playerSuffix)"
    }

    static func tooltip(raw: String, metric: AudienceMetricKind) -> String {
        let formatted = text(raw)
        guard !formatted.isEmpty else { return "" }
        let valueText = exactInteger(raw).map(groupedInteger) ?? formatted
        let prefix: String
        switch metric {
        case .online: prefix = "实时在线观众："
        case .popularity: prefix = "平台人气/热度："
        case .unknown: prefix = "观看："
        }
        return "\(prefix)\(valueText)"
    }
}

enum LiveStatus: String, Codable {
    case live
    case offline
    case carousel
    case unknown
}

struct LiveArea: Identifiable, Hashable, Codable {
    var id: String { "\(platform.rawValue)-\(areaType)-\(areaId)" }
    var platform: LivePlatform
    var areaId: String
    var areaType: String
    var areaName: String
    var typeName: String
}

struct LiveCategory: Identifiable, Hashable {
    var id: String
    var name: String
    var platform: LivePlatform
    var children: [LiveArea]
}

struct LiveRoom: Identifiable, Hashable, Codable {
    var id: String { "\(platform.rawValue)-\(roomId)" }
    var platform: LivePlatform
    var roomId: String
    var title: String
    var nick: String
    var cover: String
    var avatar: String
    var watching: String
    var area: String
    var status: LiveStatus
    var audienceMetric: AudienceMetricKind

    var isLive: Bool { status == .live }

    static func defaultAudienceMetric(for platform: LivePlatform) -> AudienceMetricKind {
        switch platform {
        case .douyin: return .online
        case .bilibili, .douyu, .huya: return .popularity
        }
    }

    private enum CodingKeys: String, CodingKey {
        case platform
        case roomId
        case title
        case nick
        case cover
        case avatar
        case watching
        case area
        case status
        case audienceMetric
    }

    init(
        platform: LivePlatform,
        roomId: String,
        title: String,
        nick: String,
        cover: String,
        avatar: String,
        watching: String,
        area: String,
        status: LiveStatus,
        audienceMetric: AudienceMetricKind? = nil
    ) {
        self.platform = platform
        self.roomId = roomId
        self.title = title
        self.nick = nick
        self.cover = cover
        self.avatar = avatar
        self.watching = watching
        self.area = area
        self.status = status
        self.audienceMetric = audienceMetric ?? Self.defaultAudienceMetric(for: platform)
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let platform = try container.decode(LivePlatform.self, forKey: .platform)
        self.platform = platform
        self.roomId = try container.decode(String.self, forKey: .roomId)
        self.title = try container.decode(String.self, forKey: .title)
        self.nick = try container.decode(String.self, forKey: .nick)
        self.cover = try container.decode(String.self, forKey: .cover)
        self.avatar = try container.decode(String.self, forKey: .avatar)
        self.watching = try container.decode(String.self, forKey: .watching)
        self.area = try container.decode(String.self, forKey: .area)
        self.status = try container.decode(LiveStatus.self, forKey: .status)
        self.audienceMetric = try container.decodeIfPresent(AudienceMetricKind.self, forKey: .audienceMetric)
            ?? Self.defaultAudienceMetric(for: platform)
    }

    func merged(with fresh: LiveRoom) -> LiveRoom {
        let freshTitle = fresh.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let freshNick = fresh.nick.trimmingCharacters(in: .whitespacesAndNewlines)
        let freshCover = fresh.cover.trimmingCharacters(in: .whitespacesAndNewlines)
        let freshAvatar = fresh.avatar.trimmingCharacters(in: .whitespacesAndNewlines)
        let freshArea = fresh.area.trimmingCharacters(in: .whitespacesAndNewlines)
        let freshWatching = fresh.watching.trimmingCharacters(in: .whitespacesAndNewlines)
        let useFreshTitle = !freshTitle.isEmpty && !(freshTitle == fresh.roomId && !title.isEmpty)

        let mergedWatching: String
        let mergedMetric: AudienceMetricKind
        if !fresh.isLive {
            mergedWatching = ""
            mergedMetric = fresh.audienceMetric == .unknown ? audienceMetric : fresh.audienceMetric
        } else if !freshWatching.isEmpty {
            mergedWatching = freshWatching
            mergedMetric = fresh.audienceMetric
        } else {
            mergedWatching = watching
            mergedMetric = audienceMetric
        }

        return LiveRoom(
            platform: platform,
            roomId: fresh.roomId.isEmpty ? roomId : fresh.roomId,
            title: useFreshTitle ? freshTitle : title,
            nick: freshNick.isEmpty ? nick : freshNick,
            cover: freshCover.isEmpty ? cover : freshCover,
            avatar: freshAvatar.isEmpty ? avatar : freshAvatar,
            watching: mergedWatching,
            area: freshArea.isEmpty ? area : freshArea,
            status: fresh.status,
            audienceMetric: mergedMetric
        )
    }
}

enum StreamFormat: String, Codable {
    case flv
    case hls
    case other
}

struct LiveQuality: Identifiable, Hashable {
    var id: String
    var name: String
    var sort: Int
    /// Platform-specific request value. Highest quality is the largest sort.
    var requestValue: String
}

struct PlayLine: Identifiable, Hashable {
    var id: String { url }
    var url: String
    var format: StreamFormat
    var codec: String?
    var headers: [String: String]
    var label: String = ""
    var leaseDuration: TimeInterval? = nil

    var displayLabel: String {
        if !label.isEmpty { return label }
        let formatText = format == .hls ? "HLS" : (format == .flv ? "FLV" : "流")
        if let codec, !codec.isEmpty {
            return "\(codec.uppercased()) · \(formatText)"
        }
        return formatText
    }
}

struct PlayResolution {
    var quality: LiveQuality
    var appliedQualityName: String
    var lines: [PlayLine]
}

enum LatencyProfile: String, Codable, CaseIterable, Identifiable {
    case ultraLow
    case balanced
    case smooth

    var id: String { rawValue }

    var title: String {
        switch self {
        case .ultraLow: return "极速低延迟"
        case .balanced: return "均衡低延迟"
        case .smooth: return "弱网防抖"
        }
    }

    var summary: String {
        switch self {
        case .ultraLow: return "目标缓冲 0.55s，紧贴直播前沿，适合稳定宽带"
        case .balanced: return "目标缓冲 0.85s，兼顾低延迟与抗抖动"
        case .smooth: return "目标缓冲 1.35s，优先避免卡顿，适合无线/跨网观看"
        }
    }

    var shortLabel: String {
        switch self {
        case .ultraLow: return "极速"
        case .balanced: return "均衡"
        case .smooth: return "防抖"
        }
    }
}

enum AppearanceMode: String, Codable, CaseIterable, Identifiable {
    case system
    case light
    case dark

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: return "跟随系统"
        case .light: return "浅色"
        case .dark: return "深色"
        }
    }
}

struct PlaybackMetricsSnapshot: Equatable {
    var codecLabel: String = "等待画面"
    var formatLabel: String = "FLV"
    var width: Int = 0
    var height: Int = 0
    var fps: Double = 0
    var bitrateKbps: Double = 0
    var bufferSeconds: Double = 0
    var targetBufferSeconds: Double = 0
    var reorderDelayMs: Int = 0
    var playbackRate: Float = 1.0
    var droppedFrames: Int = 0
    var totalFrames: Int = 0
    var firstFrameMs: Int? = nil
    var isHardwareDecoded: Bool = true
    var isCatchingUp: Bool = false

    var resolutionText: String {
        guard width > 0, height > 0 else { return "—" }
        return "\(width)×\(height)"
    }
}

enum SiteError: LocalizedError {
    case message(String)

    var errorDescription: String? {
        switch self {
        case .message(let text): return text
        }
    }
}

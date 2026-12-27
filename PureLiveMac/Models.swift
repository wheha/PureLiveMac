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

enum WatchingFormat {
    static func text(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if trimmed.contains("万") { return trimmed }
        let digits = trimmed.filter { $0.isNumber || $0 == "." }
        guard let value = Double(digits), value > 0 else { return trimmed }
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
        return trimmed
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

    var isLive: Bool { status == .live }

    func merged(with fresh: LiveRoom) -> LiveRoom {
        let freshTitle = fresh.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let freshNick = fresh.nick.trimmingCharacters(in: .whitespacesAndNewlines)
        let freshCover = fresh.cover.trimmingCharacters(in: .whitespacesAndNewlines)
        let freshAvatar = fresh.avatar.trimmingCharacters(in: .whitespacesAndNewlines)
        let freshArea = fresh.area.trimmingCharacters(in: .whitespacesAndNewlines)
        let freshWatching = fresh.watching.trimmingCharacters(in: .whitespacesAndNewlines)
        let useFreshTitle = !freshTitle.isEmpty && !(freshTitle == fresh.roomId && !title.isEmpty)
        return LiveRoom(
            platform: platform,
            roomId: fresh.roomId.isEmpty ? roomId : fresh.roomId,
            title: useFreshTitle ? freshTitle : title,
            nick: freshNick.isEmpty ? nick : freshNick,
            cover: freshCover.isEmpty ? cover : freshCover,
            avatar: freshAvatar.isEmpty ? avatar : freshAvatar,
            watching: fresh.isLive ? (freshWatching.isEmpty ? watching : freshWatching) : "",
            area: freshArea.isEmpty ? area : freshArea,
            status: fresh.status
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

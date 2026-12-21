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

    var isLive: Bool { status == .live || status == .carousel }

    var statusTitle: String {
        switch status {
        case .live: return "直播中"
        case .offline: return "未开播"
        case .carousel: return "轮播中"
        case .unknown: return ""
        }
    }

    var tabTitle: String {
        let name = nick.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty { return name }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "直播间" : trimmed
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
}

struct PlayResolution {
    var quality: LiveQuality
    var appliedQualityName: String
    var lines: [PlayLine]
}

enum SiteError: LocalizedError {
    case message(String)

    var errorDescription: String? {
        switch self {
        case .message(let text): return text
        }
    }
}

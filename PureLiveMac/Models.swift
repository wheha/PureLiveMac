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

    var isLive: Bool { status == .live || status == .carousel }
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

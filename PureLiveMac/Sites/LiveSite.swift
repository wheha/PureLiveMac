import Foundation

protocol LiveSite: AnyObject {
    var platform: LivePlatform { get }
    func categories() async throws -> [LiveCategory]
    func recommend(page: Int) async throws -> [LiveRoom]
    func rooms(in area: LiveArea, page: Int) async throws -> [LiveRoom]
    func search(_ keyword: String, page: Int) async throws -> [LiveRoom]
    func detail(for room: LiveRoom) async throws -> LiveRoom
    func qualities(for room: LiveRoom) async throws -> [LiveQuality]
    func resolve(room: LiveRoom, quality: LiveQuality) async throws -> PlayResolution
    func refreshAudience(for room: LiveRoom) async -> AudienceRefreshResult
    func resetSession()
}

extension LiveSite {
    func refreshAudience(for room: LiveRoom) async -> AudienceRefreshResult {
        .transientFailure
    }

    func resetSession() {}
}

enum SiteRegistry {
    static let bilibili = BilibiliSite()
    static let douyu = DouyuSite()
    static let huya = HuyaSite()
    static let douyin = DouyinSite()

    static func site(for platform: LivePlatform) -> LiveSite {
        switch platform {
        case .bilibili: return bilibili
        case .douyu: return douyu
        case .huya: return huya
        case .douyin: return douyin
        }
    }

    static func resetSessions() {
        bilibili.resetSession()
        douyu.resetSession()
        huya.resetSession()
        douyin.resetSession()
    }

    /// Highest advertised quality. Douyu keeps the platform order, where the
    /// first `multirates` entry is the source stream and the numeric rate is
    /// not a bitrate.
    static func highestQuality(in qualities: [LiveQuality]) -> LiveQuality? {
        qualities.max { lhs, rhs in
            if lhs.sort != rhs.sort { return lhs.sort < rhs.sort }
            return lhs.id < rhs.id
        }
    }
}

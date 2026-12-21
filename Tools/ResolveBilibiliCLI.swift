import Foundation

/// Local trial helper. Resolves a Bilibili live room with the same site code
/// as 纯粹直播, then prints JSON for an external player. The app player is
/// unchanged.
@main
enum ResolveBilibiliCLI {
    static func main() async {
        do {
            let roomId = CommandLine.arguments.dropFirst().first
            let payload = try await resolve(preferredRoomId: roomId)
            let data = try JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys])
            FileHandle.standardOutput.write(data)
            FileHandle.standardOutput.write(Data("\n".utf8))
        } catch {
            fputs("resolve failed: \(error.localizedDescription)\n", stderr)
            exit(1)
        }
    }

    private static func resolve(preferredRoomId: String?) async throws -> [String: Any] {
        let site = BilibiliSite()
        var rooms: [LiveRoom] = []
        if let preferredRoomId, !preferredRoomId.isEmpty {
            rooms = [
                LiveRoom(
                    platform: .bilibili,
                    roomId: preferredRoomId,
                    title: preferredRoomId,
                    nick: "",
                    cover: "",
                    avatar: "",
                    watching: "",
                    area: "",
                    status: .unknown
                ),
            ]
        } else {
            rooms = try await site.recommend(page: 1)
        }

        var lastError: Error?
        var fallback: [String: Any]?
        for room in rooms.prefix(12) {
            do {
                let detail = try await site.detail(for: room)
                guard detail.isLive else { continue }
                let qualities = try await site.qualities(for: detail)
                guard let best = SiteRegistry.highestQuality(in: qualities) else { continue }
                let resolution = try await site.resolve(room: detail, quality: best)
                guard let line = resolution.lines.first(where: { $0.format == .flv }) ?? resolution.lines.first else {
                    continue
                }
                let payload: [String: Any] = [
                    "platform": "bilibili",
                    "loggedIn": AccountStore.shared.isLoggedIn(.bilibili),
                    "roomId": detail.roomId,
                    "title": detail.title,
                    "nick": detail.nick,
                    "area": detail.area,
                    "requestedQuality": best.name,
                    "requestedQn": best.requestValue,
                    "appliedQuality": resolution.appliedQualityName,
                    "qualities": qualities.sorted { $0.sort > $1.sort }.map { ["name": $0.name, "qn": $0.requestValue] },
                    "format": line.format.rawValue,
                    "codec": line.codec ?? "",
                    "url": line.url,
                    "headers": line.headers,
                    "lineCount": resolution.lines.count,
                ]
                if resolution.appliedQualityName.contains("原画") || best.sort >= 10000 {
                    return payload
                }
                if fallback == nil { fallback = payload }
            } catch {
                lastError = error
            }
        }
        if let fallback { return fallback }
        if let lastError { throw lastError }
        throw SiteError.message("推荐列表里暂时没有可播房间")
    }
}

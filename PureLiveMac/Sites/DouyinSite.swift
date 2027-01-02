import Foundation

final class DouyinSite: LiveSite {
    let platform: LivePlatform = .douyin

    private let userAgent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/134.0.0.0 Safari/537.36"
    private let stateLock = NSLock()
    private var cookie = ""
    private var categoryCache: [LiveCategory] = []
    private var snapshots: [String: DouyinSnapshot] = [:]

    func categories() async throws -> [LiveCategory] {
        let html = try await HTTPClient.getText(
            "https://live.douyin.com/",
            query: ["from_nav": "1"],
            headers: try await headers()
        )
        guard let json = categoryJSON(in: html),
              let rows = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [Any] else {
            throw SiteError.message("抖音分区列表为空")
        }
        let categories = rows.compactMap { item -> LiveCategory? in
            let row = JSONBox.dict(item)
            let partition = JSONBox.dict(row["partition"])
            let id = areaId(partition)
            let name = JSONBox.string(partition["title"])
            guard !id.isEmpty, !name.isEmpty else { return nil }
            var children = JSONBox.array(row["sub_partition"]).compactMap { sub -> LiveArea? in
                let area = JSONBox.dict(JSONBox.dict(sub)["partition"])
                let childId = areaId(area)
                let childName = JSONBox.string(area["title"])
                guard !childId.isEmpty, !childName.isEmpty else { return nil }
                return LiveArea(platform: .douyin, areaId: childId, areaType: id, areaName: childName, typeName: name)
            }
            children.insert(LiveArea(platform: .douyin, areaId: id, areaType: id, areaName: name, typeName: name), at: 0)
            return LiveCategory(id: id, name: name, platform: .douyin, children: children)
        }
        guard !categories.isEmpty else { throw SiteError.message("抖音分区列表为空") }
        withStateLock { categoryCache = categories }
        return categories
    }

    func recommend(page: Int) async throws -> [LiveRoom] {
        let json = try await HTTPClient.getJSON(
            "https://live.douyin.com/webcast/feed/",
            query: [
                "aid": "6383",
                "app_name": "douyin_web",
                "need_map": "1",
                "is_draw": "1",
                "inner_from_drawer": "0",
                "enter_source": "web_homepage_hot_web_live_card",
                "source_key": "web_homepage_hot_web_live_card",
            ],
            headers: try await headers()
        )
        let root = JSONBox.dict(json)
        if let status = JSONBox.int(root["status_code"]), status != 0 {
            throw SiteError.message("抖音推荐列表被拒绝")
        }
        var rawRooms: Any? = root["data"]
        if let nested = JSONBox.dict(rawRooms)["data"] { rawRooms = nested }
        var seen = Set<String>()
        let rooms = JSONBox.array(rawRooms).compactMap { item -> LiveRoom? in
            guard let room = roomFromFeed(item), seen.insert(room.roomId).inserted else { return nil }
            return room
        }
        if rooms.isEmpty { throw SiteError.message("抖音推荐列表为空") }
        return rooms
    }

    func rooms(in area: LiveArea, page: Int) async throws -> [LiveRoom] {
        let parts = area.areaId.split(separator: ",")
        guard parts.count == 2 else { throw SiteError.message("抖音分区无效") }
        let html = try await HTTPClient.getText(
            "https://live.douyin.com/categorynew/\(parts[1])_\(parts[0])",
            headers: try await headers(referer: "https://live.douyin.com/")
        )
        let rooms = roomsFromHTML(html, area: area.areaName)
        if rooms.isEmpty { throw SiteError.message("这个抖音分区暂时没有直播") }
        return rooms
    }

    func search(_ keyword: String, page: Int) async throws -> [LiveRoom] {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        var found: [LiveRoom] = []
        var seen = Set<String>()
        func absorb(_ rooms: [LiveRoom], requireKeyword: Bool) {
            for room in rooms where seen.insert(room.id).inserted {
                if !requireKeyword
                    || room.roomId == trimmed
                    || room.title.localizedCaseInsensitiveContains(trimmed)
                    || room.nick.localizedCaseInsensitiveContains(trimmed)
                    || room.area.localizedCaseInsensitiveContains(trimmed) {
                    found.append(room)
                }
            }
        }

        if trimmed.allSatisfy(\.isNumber), let room = try? await detail(for: placeholder(trimmed)), room.isLive {
            absorb([room], requireKeyword: false)
        }
        absorb((try? await recommend(page: 1)) ?? [], requireKeyword: true)

        let cachedCategories = withStateLock { categoryCache }
        let categories = cachedCategories.isEmpty ? ((try? await categories()) ?? []) : cachedCategories
        for category in categories {
            let areas = category.children.filter {
                $0.areaName.localizedCaseInsensitiveContains(trimmed) || category.name.localizedCaseInsensitiveContains(trimmed)
            }
            for area in areas.prefix(2) {
                absorb((try? await rooms(in: area, page: 1)) ?? [], requireKeyword: false)
            }
        }
        if let partitions = try? await searchPartitions(trimmed) {
            for area in partitions.prefix(3) {
                absorb((try? await rooms(in: area, page: 1)) ?? [], requireKeyword: false)
            }
        }
        if found.isEmpty {
            throw SiteError.message("没有搜到抖音直播间")
        }
        return found
    }

    func detail(for room: LiveRoom) async throws -> LiveRoom {
        try await loadSnapshot(room.roomId, maxAge: 0).room
    }

    func qualities(for room: LiveRoom) async throws -> [LiveQuality] {
        let snapshot = try await loadSnapshot(room.roomId, maxAge: 30)
        guard !snapshot.qualities.isEmpty else { throw SiteError.message("抖音没有返回画质列表") }
        return snapshot.qualities
    }

    func resolve(room: LiveRoom, quality: LiveQuality) async throws -> PlayResolution {
        let snapshot = try await loadSnapshot(room.roomId, maxAge: 8, consumeForResolve: true)
        guard let selected = snapshot.qualities.first(where: { $0.id == quality.id }) ?? SiteRegistry.highestQuality(in: snapshot.qualities),
              let urls = snapshot.urls[selected.id], !urls.isEmpty else {
            throw SiteError.message("抖音没有返回可播放地址")
        }
        let playHeaders = [
            "User-Agent": userAgent,
            "Referer": "https://live.douyin.com/",
        ]
        let lines = urls.compactMap { url -> PlayLine? in
            guard url.hasPrefix("http") else { return nil }
            let isHLS = url.lowercased().contains(".m3u8")
            let label = isHLS ? "HLS 备用" : "FLV · \(selected.name)"
            return PlayLine(
                url: url,
                format: isHLS ? .hls : .flv,
                codec: nil,
                headers: playHeaders,
                label: label
            )
        }.sorted { lhs, rhs in
            if lhs.format != rhs.format { return lhs.format == .flv && rhs.format != .flv }
            return lhs.url < rhs.url
        }
        guard !lines.isEmpty else { throw SiteError.message("抖音没有返回可播放地址") }
        return PlayResolution(quality: selected, appliedQualityName: selected.name, lines: lines)
    }

    private func loadSnapshot(
        _ roomId: String,
        maxAge: TimeInterval? = nil,
        consumeForResolve: Bool = false
    ) async throws -> DouyinSnapshot {
        let cached: DouyinSnapshot? = withStateLock {
            guard let entry = snapshots[roomId] else { return nil }
            guard let maxAge else { return entry }
            guard maxAge > 0, Date().timeIntervalSince(entry.fetchedAt) < maxAge else { return nil }
            if consumeForResolve {
                guard !entry.usedForResolve else { return nil }
                snapshots[roomId]?.usedForResolve = true
                return entry
            }
            return entry
        }
        if let cached { return cached }
        let html = try await HTTPClient.getText(
            "https://live.douyin.com/\(roomId)",
            headers: try await headers(referer: "https://live.douyin.com/")
        )
        let state = roomState(in: html)
        let roomInfo = JSONBox.dict(JSONBox.dict(state["roomStore"])["roomInfo"])
        let roomData = JSONBox.dict(roomInfo["room"])
        let owner = JSONBox.dict(roomData["owner"]).isEmpty ? JSONBox.dict(roomInfo["anchor"]) : JSONBox.dict(roomData["owner"])
        let streams = streamMap(in: html)
        let names = qualityNames(in: html)
        let qualities = rankedQualities(streams: streams, names: names)
        if qualities.isEmpty && roomData.isEmpty && owner.isEmpty && roomInfo.isEmpty {
            throw SiteError.message("抖音房间页没有直播信息")
        }

        let statusCode = JSONBox.int(roomData["status"])
        let live = (statusCode == nil || statusCode == 2) && !qualities.isEmpty
        let onlineText = Self.extractOnlineViewers(from: roomData)
        let resolvedOnline = onlineText.isEmpty ? Self.extractOnlineViewers(from: roomInfo) : onlineText
        let room = LiveRoom(
            platform: .douyin,
            roomId: firstText([roomInfo["web_rid"], owner["web_rid"], roomId]),
            title: firstText([roomData["title"], roomId]),
            nick: firstText([owner["nickname"]]),
            cover: firstImage(roomData["cover"]),
            avatar: firstImage(owner["avatar_thumb"]),
            watching: live ? resolvedOnline : "",
            area: "",
            status: live ? .live : .offline,
            audienceMetric: .online
        )
        var urls: [String: [String]] = [:]
        for quality in qualities {
            urls[quality.id] = playableURLs(JSONBox.dict(streams[quality.id]))
        }
        let snapshot = DouyinSnapshot(
            room: room,
            qualities: qualities,
            urls: urls,
            fetchedAt: Date(),
            usedForResolve: consumeForResolve
        )
        withStateLock {
            snapshots[roomId] = snapshot
        }
        return snapshot
    }

    private func rankedQualities(streams: [String: Any], names: [String: String]) -> [LiveQuality] {
        var qualities: [LiveQuality] = []
        var seenStreams = Set<String>()
        for (rawKey, value) in streams {
            let key = rawKey.lowercased()
            let urls = playableURLs(JSONBox.dict(value))
            guard !urls.isEmpty, !isAudioOnly(key, urls) else { continue }
            let signature = urls.sorted().joined(separator: "\u{0}")
            guard seenStreams.insert(signature).inserted else { continue }
            qualities.append(
                LiveQuality(
                    id: key,
                    name: names[key] ?? qualityName(key),
                    sort: qualityRank(key),
                    requestValue: key
                )
            )
        }
        return qualities.sorted { lhs, rhs in
            if lhs.sort != rhs.sort { return lhs.sort > rhs.sort }
            return lhs.id < rhs.id
        }
    }

    private func playableURLs(_ stream: [String: Any]) -> [String] {
        let main = JSONBox.dict(stream["main"])
        var urls: [String] = []
        for key in ["flv", "hls"] {
            let url = JSONBox.string(main[key]).replacingOccurrences(of: "\\u0026", with: "&")
            if url.hasPrefix("http"), !urls.contains(url) { urls.append(url) }
        }
        return urls
    }

    private func streamMap(in html: String) -> [String: Any] {
        // A room page embeds several pull payloads. The first one can be a
        // preview whose origin URL is the same as 超清. Keep the payload with
        // the most video tiers, and prefer one whose origin URL is distinct.
        var best: [String: Any] = [:]
        var bestScore = -1
        var searchStart = html.startIndex
        let marker = "{\\\"common\\\":"
        while let markerRange = html.range(of: marker, range: searchStart..<html.endIndex) {
            defer { searchStart = markerRange.upperBound }
            guard let payload = jsonString(in: html, markerRange: markerRange),
                  let data = payload.data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: data) else {
                continue
            }
            let streams = JSONBox.dict(JSONBox.dict(object)["data"])
            let videoKeys = streams.keys.filter { key in
                !isAudioOnly(key, playableURLs(JSONBox.dict(streams[key])))
            }
            let origin = playableURLs(JSONBox.dict(streams["origin"])).first ?? ""
            let hd = playableURLs(JSONBox.dict(streams["hd"])).first ?? ""
            let distinctOrigin = !origin.isEmpty && origin != hd ? 1 : 0
            let score = videoKeys.count * 10 + distinctOrigin
            if score > bestScore {
                bestScore = score
                best = streams
            }
        }
        if best.isEmpty {
            let text = html.replacingOccurrences(of: "\\\"", with: "\"").replacingOccurrences(of: "\\u0026", with: "&")
            for key in ["flv_pull_url", "hls_pull_url_map"] {
                guard let marker = text.range(of: "\"\(key)\":"),
                      let start = text[marker.upperBound...].firstIndex(of: "{"),
                      let json = balanced(text, from: start, open: "{", close: "}"),
                      let data = json.data(using: .utf8),
                      let dict = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                    continue
                }
                let field = key == "flv_pull_url" ? "flv" : "hls"
                for (rawKey, rawURL) in dict {
                    let url = JSONBox.string(rawURL)
                    guard url.hasPrefix("http") else { continue }
                    let normalizedKey = rawKey.lowercased()
                    var entry = JSONBox.dict(best[normalizedKey])
                    var main = JSONBox.dict(entry["main"])
                    main[field] = url
                    entry["main"] = main
                    best[normalizedKey] = entry
                }
            }
        }
        return best
    }

    private func qualityNames(in html: String) -> [String: String] {
        var names: [String: String] = [:]
        let text = html.replacingOccurrences(of: "\\\"", with: "\"")
        guard let regex = try? NSRegularExpression(pattern: #""name":"([^"]+)","sdk_key":"([^"]+)""#) else { return names }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        regex.enumerateMatches(in: text, range: range) { match, _, _ in
            guard let match, match.numberOfRanges == 3,
                  let nameRange = Range(match.range(at: 1), in: text),
                  let keyRange = Range(match.range(at: 2), in: text) else { return }
            names[String(text[keyRange]).lowercased()] = String(text[nameRange])
        }
        return names
    }

    private func roomState(in html: String) -> [String: Any] {
        guard let regex = try? NSRegularExpression(pattern: #"\{\\"state\\":\{\\"appStore.*?\]\\n"#),
              let match = regex.firstMatch(in: html, range: NSRange(html.startIndex..<html.endIndex, in: html)),
              let range = Range(match.range, in: html) else {
            return [:]
        }
        let raw = String(html[range])
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\\\"", with: "\"")
            .replacingOccurrences(of: "\\\\", with: "\\")
            .replacingOccurrences(of: "]\\n", with: "")
        guard let data = raw.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) else {
            return [:]
        }
        return JSONBox.dict(JSONBox.dict(object)["state"])
    }

    private func roomsFromHTML(_ html: String, area: String) -> [LiveRoom] {
        let text = html.replacingOccurrences(of: "\\\"", with: "\"")
        guard let regex = try? NSRegularExpression(pattern: #""web_rid":"(\d+)""#) else { return [] }
        let matches = regex.matches(in: text, range: NSRange(text.startIndex..<text.endIndex, in: text))
        var rooms: [LiveRoom] = []
        var seen = Set<String>()
        for (index, match) in matches.enumerated() {
            guard let idRange = Range(match.range(at: 1), in: text),
                  let matchRange = Range(match.range, in: text) else { continue }
            let roomId = String(text[idRange])
            guard seen.insert(roomId).inserted else { continue }
            let previousEnd: String.Index
            if index > 0, let previous = Range(matches[index - 1].range, in: text) {
                previousEnd = previous.upperBound
            } else {
                previousEnd = text.startIndex
            }
            let nextStart: String.Index
            if index + 1 < matches.count, let next = Range(matches[index + 1].range, in: text) {
                nextStart = next.lowerBound
            } else {
                nextStart = text.endIndex
            }
            let before = String(text[previousEnd..<matchRange.lowerBound])
            let after = String(text[matchRange.upperBound..<nextStart])
            let statusMatch = Self.lastCapture(before, pattern: #""status":(\d+)"#) ?? firstCapture(after, pattern: #""status":(\d+)"#)
            if statusMatch == "4" { continue }
            let title = Self.lastCapture(before, pattern: #""title":"([^"]+)""#) ?? roomId
            let nick = Self.lastCapture(before, pattern: #""nickname":"([^"]+)""#) ?? ""
            let watching = Self.extractOnlineViewers(fromHTMLSegment: before)
            let cover = firstCapture(after, pattern: #""cover":"(https?[^"]+)""#)
                ?? firstCapture(before, pattern: #""url_list":\["(https?[^"]+)""#)
                ?? ""
            let avatar = firstCapture(after, pattern: #""avatar":"(https?[^"]+)""#) ?? ""
            rooms.append(
                LiveRoom(
                    platform: .douyin,
                    roomId: roomId,
                    title: JSONBox.decodeHTML(title),
                    nick: JSONBox.decodeHTML(nick),
                    cover: cover.replacingOccurrences(of: "\\u0026", with: "&"),
                    avatar: avatar.replacingOccurrences(of: "\\u0026", with: "&"),
                    watching: watching,
                    area: area,
                    status: .live,
                    audienceMetric: .online
                )
            )
        }
        return rooms
    }

    private func roomFromFeed(_ item: Any) -> LiveRoom? {
        let envelope = JSONBox.dict(item)
        if let roomStatus = JSONBox.int(envelope["room_status"]), roomStatus != 0 { return nil }
        let embedded = decodeEmbedded(envelope["data"])
        let room = [embedded, JSONBox.dict(envelope["room"]), envelope].first { looksLikeRoom($0) } ?? [:]
        guard !room.isEmpty else { return nil }
        if let status = JSONBox.int(room["status"]), status == 4 { return nil }
        let owner = JSONBox.dict(room["owner"]).isEmpty ? JSONBox.dict(envelope["owner"]) : JSONBox.dict(room["owner"])
        let roomId = firstText([envelope["web_rid"], owner["web_rid"], room["web_rid"], room["id_str"]])
        guard !roomId.isEmpty else { return nil }
        return LiveRoom(
            platform: .douyin,
            roomId: roomId,
            title: firstText([room["title"], envelope["title"], owner["nickname"]]),
            nick: firstText([owner["nickname"], envelope["nickname"]]),
            cover: firstImage(room["cover"]),
            avatar: firstImage(owner["avatar_thumb"]),
            watching: Self.extractOnlineViewers(from: room),
            area: firstText([envelope["tag_name"], room["game_tag"]]),
            status: .live,
            audienceMetric: .online
        )
    }

    private func searchPartitions(_ keyword: String) async throws -> [LiveArea] {
        let json = try await HTTPClient.getJSON(
            "https://live.douyin.com/webcast/web/partition/search/",
            query: ["keyword": keyword, "aid": "6383"],
            headers: try await headers()
        )
        return JSONBox.array(JSONBox.dict(JSONBox.dict(json)["data"])["SearchResult"]).compactMap { item in
            let partition = JSONBox.dict(JSONBox.dict(item)["partition"])
            let id = areaId(partition)
            let name = JSONBox.string(partition["title"])
            guard !id.isEmpty else { return nil }
            return LiveArea(platform: .douyin, areaId: id, areaType: id, areaName: name, typeName: name)
        }
    }

    private func headers(referer: String = "https://live.douyin.com") async throws -> [String: String] {
        var currentCookie = withStateLock { cookie }
        if currentCookie.isEmpty {
            let (_, response) = try await HTTPClient.getResponse(
                "https://live.douyin.com/",
                query: ["from_nav": "1"],
                headers: ["User-Agent": userAgent, "Referer": "https://live.douyin.com"]
            )
            let fetched = anonymousCookie(from: response)
            withStateLock {
                cookie = fetched
            }
            currentCookie = fetched
        }
        var headers = [
            "User-Agent": userAgent,
            "Referer": referer,
            "Authority": "live.douyin.com",
        ]
        let merged = CookieSupport.merge(currentCookie, AccountStore.shared.cookie(for: .douyin))
        if !merged.isEmpty { headers["Cookie"] = merged }
        return headers
    }

    func resetSession() {
        withStateLock {
            cookie = ""
            snapshots = [:]
        }
    }

    private func withStateLock<T>(_ body: () -> T) -> T {
        stateLock.lock()
        defer { stateLock.unlock() }
        return body()
    }

    private func anonymousCookie(from response: HTTPURLResponse) -> String {
        var pairs: [String] = []
        let blobs = response.allHeaderFields.compactMap { key, value -> String? in
            guard String(describing: key).lowercased() == "set-cookie" else { return nil }
            return String(describing: value)
        }
        let joined = blobs.joined(separator: "\n")
        for name in ["ttwid", "UIFID_TEMP"] {
            if let value = firstCapture(joined, pattern: "\(name)=([^;,\\s]+)") {
                pairs.append("\(name)=\(value)")
            }
        }
        return pairs.joined(separator: "; ")
    }

    private func categoryJSON(in html: String) -> String? {
        let text = html.replacingOccurrences(of: "\\\"", with: "\"")
        guard let marker = text.range(of: "\"categoryData\":") else { return nil }
        guard let start = text[marker.upperBound...].firstIndex(of: "[") else { return nil }
        return balanced(text, from: start, open: "[", close: "]")
    }

    private func jsonString(in html: String, markerRange: Range<String.Index>) -> String? {
        var quote = markerRange.lowerBound
        while quote > html.startIndex {
            let previous = html.index(before: quote)
            if html[previous] == "\"" {
                quote = previous
                break
            }
            quote = previous
        }
        guard html[quote] == "\"" else { return nil }
        var index = html.index(after: quote)
        var escaped = false
        while index < html.endIndex {
            let character = html[index]
            if escaped {
                escaped = false
            } else if character == "\\" {
                escaped = true
            } else if character == "\"" {
                let quoted = String(html[quote...index])
                guard let data = "[\(quoted)]".data(using: .utf8),
                      let array = try? JSONSerialization.jsonObject(with: data) as? [String] else {
                    return nil
                }
                return array.first
            }
            index = html.index(after: index)
        }
        return nil
    }

    private func balanced(_ text: String, from start: String.Index, open: Character, close: Character) -> String? {
        var depth = 0
        var inString = false
        var escaped = false
        var index = start
        while index < text.endIndex {
            let character = text[index]
            if inString {
                if escaped { escaped = false }
                else if character == "\\" { escaped = true }
                else if character == "\"" { inString = false }
            } else if character == "\"" {
                inString = true
            } else if character == open {
                depth += 1
            } else if character == close {
                depth -= 1
                if depth == 0 { return String(text[start...index]) }
            }
            index = text.index(after: index)
        }
        return nil
    }

    private func areaId(_ partition: [String: Any]) -> String {
        let id = JSONBox.string(partition["id_str"])
        let type = JSONBox.string(partition["type"])
        guard !id.isEmpty, !type.isEmpty else { return "" }
        return "\(id),\(type)"
    }

    private func qualityRank(_ key: String) -> Int {
        switch key.lowercased() {
        case "origin", "origion": return 6_000_000
        case "full_hd1", "uhd": return 5_000_000
        case "hd1", "hd": return 4_000_000
        case "sd2", "sd": return 3_000_000
        case "sd1", "ld": return 2_000_000
        case "md": return 1_000_000
        default: return 0
        }
    }

    private func qualityName(_ key: String) -> String {
        switch key.lowercased() {
        case "origin", "origion": return "原画"
        case "full_hd1", "uhd": return "蓝光"
        case "hd1", "hd": return "超清"
        case "sd2", "sd": return "高清"
        case "sd1", "ld": return "标清"
        default: return key
        }
    }

    private func isAudioOnly(_ key: String, _ urls: [String]) -> Bool {
        let token = key.lowercased().filter { $0.isLetter || $0.isNumber }
        if ["ao", "audio", "audioonly"].contains(token) { return true }
        return urls.allSatisfy { $0.contains("only_audio=1") }
    }

    private func decodeEmbedded(_ value: Any?) -> [String: Any] {
        if let dict = value as? [String: Any] { return dict }
        guard let text = value as? String, let data = text.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) else { return [:] }
        return JSONBox.dict(object)
    }

    private func looksLikeRoom(_ value: [String: Any]) -> Bool {
        value["owner"] is [String: Any] || value["title"] != nil || value["id_str"] != nil || value["stream_url"] is [String: Any]
    }

    private func firstText(_ values: [Any?]) -> String {
        for value in values {
            let text = JSONBox.string(value)
            if !text.isEmpty, text != "nil" { return text }
        }
        return ""
    }

    private func firstImage(_ value: Any?) -> String {
        let list = JSONBox.array(JSONBox.dict(value)["url_list"])
        return JSONBox.string(list.first)
    }

    private func placeholder(_ roomId: String) -> LiveRoom {
        LiveRoom(platform: .douyin, roomId: roomId, title: roomId, nick: "", cover: "", avatar: "", watching: "", area: "", status: .unknown)
    }

    private func firstCapture(_ text: String, pattern: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, range: range), match.numberOfRanges > 1,
              let swiftRange = Range(match.range(at: 1), in: text) else { return nil }
        return String(text[swiftRange])
    }

    static func extractOnlineViewers(from room: [String: Any]) -> String {
        let concurrentKeys = ["user_count", "user_count_str", "online_user_count", "online_user_for_anchor"]
        for key in concurrentKeys {
            if let text = positiveAudienceCandidate(room[key]) { return text }
        }
        let viewStats = JSONBox.dict(room["room_view_stats"])
        for key in concurrentKeys {
            if let text = positiveAudienceCandidate(viewStats[key]) { return text }
        }
        let roomStats = JSONBox.dict(room["stats"])
        for key in concurrentKeys {
            if let text = positiveAudienceCandidate(roomStats[key]) { return text }
        }
        return ""
    }

    static func extractOnlineViewers(fromHTMLSegment segment: String) -> String {
        let patterns = [
            #""user_count":(\d+)"#,
            #""user_count_str":"([^"]+)""#,
            #""online_user_count":(\d+)"#,
            #""online_user_for_anchor":(\d+)"#,
        ]
        for pattern in patterns {
            if let raw = lastCapture(segment, pattern: pattern),
               let text = positiveAudienceCandidate(raw) {
                return text
            }
        }
        return ""
    }

    private static func positiveAudienceCandidate(_ value: Any?) -> String? {
        guard let value, !(value is NSNull) else { return nil }
        if value is Bool { return nil }
        let text: String
        if let intValue = value as? Int {
            guard intValue > 0 else { return nil }
            text = String(intValue)
        } else if let number = value as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() { return nil }
            let doubleValue = number.doubleValue
            guard doubleValue.isFinite, doubleValue > 0, doubleValue < Double(Int64.max) else { return nil }
            text = doubleValue == floor(doubleValue) ? String(Int64(doubleValue)) : number.stringValue
        } else if let rawString = value as? String {
            text = rawString.trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            return nil
        }
        guard !text.isEmpty, text != "null", text != "nil", !text.contains("看过") else { return nil }
        guard !WatchingFormat.text(text).isEmpty else { return nil }
        return text
    }

    private static func lastCapture(_ text: String, pattern: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        let matches = regex.matches(in: text, range: range)
        guard let match = matches.last, match.numberOfRanges > 1,
              let swiftRange = Range(match.range(at: 1), in: text) else { return nil }
        return String(text[swiftRange])
    }
}

private struct DouyinSnapshot {
    var room: LiveRoom
    var qualities: [LiveQuality]
    var urls: [String: [String]]
    var fetchedAt: Date
    var usedForResolve: Bool = false
}

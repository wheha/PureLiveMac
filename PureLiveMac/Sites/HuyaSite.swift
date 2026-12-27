import Foundation

final class HuyaSite: LiveSite {
    let platform: LivePlatform = .huya

    private let mobileUA = "Mozilla/5.0 (Linux; Android 11; Pixel 5) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/90.0.4430.91 Mobile Safari/537.36 Edg/117.0.0.0"
    private let pageUA = "HYSDK(Windows,30000002)_APP(pc_exe&7100004&official)_SDK(trans&2.40.0.6448)"
    private var viewerUID: Int?
    private let signatureLock = NSLock()
    private let cacheLock = NSLock()
    private var lastSignatureMillis = 0
    private var roomCache: [String: HuyaRoomSnapshot] = [:]

    func categories() async throws -> [LiveCategory] {
        let parents = [("1", "网游"), ("2", "单机"), ("8", "娱乐"), ("3", "手游")]
        var categories: [LiveCategory] = []
        for parent in parents {
            let json = try await HTTPClient.getJSON(
                "https://live.cdn.huya.com/liveconfig/game/bussLive",
                query: ["bussType": parent.0],
                headers: ["User-Agent": mobileUA]
            )
            let children = JSONBox.array(JSONBox.dict(json)["data"]).compactMap { item -> LiveArea? in
                let row = JSONBox.dict(item)
                let gid = gidString(row["gid"])
                guard !gid.isEmpty else { return nil }
                return LiveArea(platform: .huya, areaId: gid, areaType: parent.0, areaName: JSONBox.string(row["gameFullName"]), typeName: parent.1)
            }
            categories.append(LiveCategory(id: parent.0, name: parent.1, platform: .huya, children: children))
        }
        return categories
    }

    func recommend(page: Int) async throws -> [LiveRoom] {
        try await liveList(gameId: nil, page: page)
    }

    func rooms(in area: LiveArea, page: Int) async throws -> [LiveRoom] {
        try await liveList(gameId: area.areaId, page: page)
    }

    func search(_ keyword: String, page: Int) async throws -> [LiveRoom] {
        let start = (page - 1) * 20
        let json = try await HTTPClient.getJSON(
            "https://search.cdn.huya.com/",
            query: [
                "m": "Search",
                "do": "getSearchContent",
                "q": keyword,
                "uid": "0",
                "v": "4",
                "typ": "-5",
                "livestate": "0",
                "rows": "20",
                "start": "\(start)",
            ],
            headers: ["User-Agent": mobileUA, "Referer": "https://www.huya.com/"]
        )
        let docs = JSONBox.array(JSONBox.dict(JSONBox.dict(JSONBox.dict(json)["response"])["3"])["docs"])
        return docs.map { item in
            let row = JSONBox.dict(item)
            let live = JSONBox.int(row["gameLiveOn"]) == 1 || JSONBox.string(row["gameLiveOn"]) == "1"
            return LiveRoom(
                platform: .huya,
                roomId: JSONBox.string(row["room_id"]),
                title: JSONBox.string(row["game_introduction"]).isEmpty ? JSONBox.string(row["game_roomName"]) : JSONBox.string(row["game_introduction"]),
                nick: JSONBox.string(row["game_nick"]),
                cover: JSONBox.string(row["game_screenshot"]),
                avatar: JSONBox.string(row["game_imgUrl"]),
                watching: JSONBox.string(row["game_total_count"]),
                area: JSONBox.string(row["game_name"]),
                status: live ? .live : .offline
            )
        }
    }

    func detail(for room: LiveRoom) async throws -> LiveRoom {
        let snapshot = try await loadSnapshot(room.roomId, maxAge: 0)
        return snapshot.room
    }

    func qualities(for room: LiveRoom) async throws -> [LiveQuality] {
        let snapshot = try await loadSnapshot(room.roomId, maxAge: 30)
        let rates = snapshot.rates.isEmpty ? [(name: "原画", bitRate: 0)] : snapshot.rates
        return QualityPolicy.huyaQualities(rates: rates, loggedIn: AccountStore.shared.isLoggedIn(.huya))
    }

    func resetSession() {
        withCacheLock {
            viewerUID = nil
            roomCache = [:]
        }
    }

    func resolve(room: LiveRoom, quality: LiveQuality) async throws -> PlayResolution {
        let snapshot = try await loadSnapshot(room.roomId, maxAge: 8, consumeForResolve: true)
        let bitRate = Int(quality.requestValue) ?? 0
        let uid = try await anonymousUID()
        // Source quality is bitRate 0. Keep FLV and HLS of that same tier.
        // FLV is listed first because that is the line Pure Live uses for the
        // highest picture; HLS is the fallback of the same quality, not a lower one.
        let ordered = snapshot.lines.filter(\.isFLV) + snapshot.lines.filter { !$0.isFLV }
        let headers = [
            "User-Agent": mobileUA,
            "Referer": "https://www.huya.com/",
            "Origin": "https://www.huya.com",
        ]
        var lines: [PlayLine] = []
        // Sign each line while keeping server priority order; isolate single-line failures.
        let results = await withTaskGroup(of: (Int, PlayLine?).self) { group in
            for (index, line) in ordered.enumerated() {
                group.addTask { [weak self] in
                    guard let self else { return (index, nil) }
                    guard let url = try? self.signedURL(line: line, bitRate: bitRate, uid: uid) else {
                        return (index, nil)
                    }
                    let cdnName = Self.friendlyCDNName(line.cdnType)
                    let formatLabel = line.isFLV ? "FLV" : "HLS"
                    let playLine = PlayLine(
                        url: url,
                        format: line.isFLV ? .flv : .hls,
                        codec: "avc",
                        headers: headers,
                        label: "\(cdnName) · \(formatLabel)",
                        leaseDuration: line.isFLV ? 105 : nil
                    )
                    return (index, playLine)
                }
            }
            var collected: [(Int, PlayLine)] = []
            for await (index, line) in group {
                if let line { collected.append((index, line)) }
            }
            return collected.sorted { $0.0 < $1.0 }.map(\.1)
        }
        var seen = Set<String>()
        for line in results where seen.insert(line.url).inserted {
            lines.append(line)
        }
        guard !lines.isEmpty else { throw SiteError.message("虎牙没有返回可播放地址") }
        return PlayResolution(quality: quality, appliedQualityName: quality.name, lines: lines)
    }

    private static func friendlyCDNName(_ cdnType: String) -> String {
        switch cdnType.uppercased() {
        case "AL": return "阿里线路"
        case "TX": return "腾讯线路"
        case "HW": return "华为线路"
        case "HS": return "火山线路"
        case "WS": return "网宿线路"
        case "BD": return "百度线路"
        case "HY": return "虎牙线路"
        default:
            return cdnType.isEmpty ? "虎牙线路" : "\(cdnType) 线路"
        }
    }

    private func liveList(gameId: String?, page: Int) async throws -> [LiveRoom] {
        var query = ["m": "LiveList", "do": "getLiveListByPage", "tagAll": "0", "page": "\(page)"]
        if let gameId { query["gameId"] = gameId }
        let text = try await HTTPClient.getText(
            "https://www.huya.com/cache.php",
            query: query,
            headers: ["User-Agent": mobileUA, "Referer": "https://www.huya.com/", "Origin": "https://www.huya.com"]
        )
        let json = try JSONSerialization.jsonObject(with: Data(text.utf8))
        return Self.parseBrowseRooms(from: JSONBox.array(JSONBox.dict(JSONBox.dict(json)["data"])["datas"]))
    }

    static func parseBrowseRooms(from list: [Any]) -> [LiveRoom] {
        let replayTags: Set<String> = ["重播", "录播", "轮播"]
        return list.compactMap { item -> LiveRoom? in
            let row = JSONBox.dict(item)
            let roomId = JSONBox.string(row["profileRoom"])
            guard !roomId.isEmpty else { return nil }
            if JSONBox.string(row["isReplay"]) == "1" || (row["isReplay"] as? Bool) == true {
                return nil
            }
            if let liveOn = JSONBox.int(row["gameLiveOn"]), liveOn != 1 {
                return nil
            }
            let tag = JSONBox.string(row["recommendTagName"]).trimmingCharacters(in: .whitespacesAndNewlines)
            if replayTags.contains(tag) {
                return nil
            }
            var cover = JSONBox.string(row["screenshot"])
            if !cover.isEmpty, !cover.contains("?") { cover += "?x-oss-process=style/w338_h190&" }
            let title = JSONBox.string(row["introduction"])
            return LiveRoom(
                platform: .huya,
                roomId: roomId,
                title: title.isEmpty ? JSONBox.string(row["roomName"]) : title,
                nick: JSONBox.string(row["nick"]),
                cover: cover,
                avatar: JSONBox.string(row["avatar180"]),
                watching: JSONBox.string(row["totalCount"]),
                area: JSONBox.string(row["gameFullName"]),
                status: .live
            )
        }
    }

    private func loadSnapshot(
        _ roomId: String,
        maxAge: TimeInterval? = nil,
        consumeForResolve: Bool = false
    ) async throws -> HuyaRoomSnapshot {
        let cached: HuyaRoomSnapshot? = withCacheLock {
            guard let entry = roomCache[roomId] else { return nil }
            guard let maxAge else { return entry }
            guard maxAge > 0, Date().timeIntervalSince(entry.fetchedAt) < maxAge else { return nil }
            if consumeForResolve {
                guard !entry.usedForResolve else { return nil }
                roomCache[roomId]?.usedForResolve = true
                return entry
            }
            return entry
        }
        if let cached { return cached }
        var pageHeaders = ["User-Agent": pageUA, "Referer": "https://www.huya.com/", "Origin": "https://www.huya.com"]
        let loginCookie = AccountStore.shared.cookie(for: .huya)
        if !loginCookie.isEmpty { pageHeaders["Cookie"] = loginCookie }
        let html = try await HTTPClient.getText(
            "https://www.huya.com/\(roomId)",
            headers: pageHeaders
        )
        guard let roomJSON = jsonObject(in: html, after: "TT_ROOM_DATA") else {
            throw SiteError.message("虎牙房间页没有房间信息")
        }
        let roomData = JSONBox.dict(try JSONSerialization.jsonObject(with: Data(roomJSON.utf8)))
        let living = JSONBox.string(roomData["state"]) == "ON"
            && JSONBox.string(roomData["isReplay"]) != "1"
            && (roomData["isReplay"] as? Bool) != true
        var streamRoot: [String: Any] = [:]
        if let streamJSON = jsonObject(in: html, after: "stream:"),
           let parsed = try? JSONSerialization.jsonObject(with: Data(streamJSON.utf8)) {
            streamRoot = JSONBox.dict(parsed)
        } else if living {
            throw SiteError.message("虎牙房间页没有直播流信息")
        }
        let streamData = JSONBox.dict(JSONBox.array(streamRoot["data"]).first)
        let liveInfo = JSONBox.dict(streamData["gameLiveInfo"])
        var lines: [HuyaLine] = []
        var presenter = 0
        if living {
            for item in JSONBox.array(streamData["gameStreamInfoList"]) {
                let row = JSONBox.dict(item)
                presenter = JSONBox.int(row["lChannelId"]) ?? presenter
                let streamName = JSONBox.string(row["sStreamName"])
                let cdnType = JSONBox.string(row["sCdnType"])
                let flv = JSONBox.string(row["sFlvUrl"])
                let hls = JSONBox.string(row["sHlsUrl"])
                if !flv.isEmpty {
                    lines.append(HuyaLine(base: secure(flv), streamName: streamName, antiCode: JSONBox.string(row["sFlvAntiCode"]), isFLV: true, presenterUID: presenter, cdnType: cdnType))
                }
                if !hls.isEmpty {
                    lines.append(HuyaLine(base: secure(hls), streamName: streamName, antiCode: JSONBox.string(row["sHlsAntiCode"]), isFLV: false, presenterUID: presenter, cdnType: cdnType))
                }
            }
        }
        let rates = JSONBox.array(streamRoot["vMultiStreamInfo"]).compactMap { item -> (name: String, bitRate: Int)? in
            let row = JSONBox.dict(item)
            let name = JSONBox.string(row["sDisplayName"])
            if name.contains("HDR") { return nil }
            return (name, JSONBox.int(row["iBitRate"]) ?? 0)
        }
        let title = JSONBox.string(liveInfo["introduction"])
        let nick = JSONBox.string(liveInfo["nick"])
        let cover = JSONBox.string(liveInfo["screenshot"])
        let avatar = JSONBox.string(liveInfo["avatar180"])
        let area = JSONBox.string(liveInfo["gameFullName"])
        let room = LiveRoom(
            platform: .huya,
            roomId: roomId,
            title: title.isEmpty ? JSONBox.string(roomData["intro"]) : title,
            nick: nick.isEmpty ? JSONBox.string(roomData["nick"]) : nick,
            cover: cover.isEmpty ? JSONBox.string(roomData["screenshot"]) : cover,
            avatar: avatar.isEmpty ? JSONBox.string(roomData["avatar"]) : avatar,
            watching: living ? JSONBox.string(liveInfo["totalCount"]) : "",
            area: area.isEmpty ? JSONBox.string(roomData["gameFullName"]) : area,
            status: living ? .live : .offline
        )
        let snapshot = HuyaRoomSnapshot(
            room: room,
            lines: lines,
            rates: rates,
            fetchedAt: Date(),
            usedForResolve: consumeForResolve
        )
        withCacheLock {
            roomCache[roomId] = snapshot
        }
        return snapshot
    }

    private func signedURL(line: HuyaLine, bitRate: Int, uid: Int) throws -> String {
        var anti = line.antiCode.trimmingCharacters(in: .whitespacesAndNewlines)
        if anti.contains("fm=") {
            anti = try buildAntiCode(stream: line.streamName, uid: uid, antiCode: anti)
        }
        guard !anti.isEmpty else { throw SiteError.message("虎牙防盗链为空") }
        if !anti.contains("codec=") { anti += "&codec=264" }
        anti = replaceQuery(anti, key: "ratio", value: bitRate > 0 ? "\(bitRate)" : nil)
        let ext = line.isFLV ? "flv" : "m3u8"
        return "\(line.base)/\(line.streamName).\(ext)?\(anti)"
    }

    private func buildAntiCode(stream: String, uid: Int, antiCode: String) throws -> String {
        let original = queryMap(antiCode)
        guard let encodedFM = original["fm"], !encodedFM.isEmpty else { return antiCode }
        let ctype = original["ctype"]?.isEmpty == false ? original["ctype"]! : "huya_webh5"
        let platformId = original["t"]?.isEmpty == false ? original["t"]! : "100"
        let now = Int(Date().timeIntervalSince1970 * 1000)
        signatureLock.lock()
        let currentMillis = max(now, lastSignatureMillis + 1)
        lastSignatureMillis = currentMillis
        signatureLock.unlock()
        guard let wsTimeRaw = original["wsTime"], Int(wsTimeRaw, radix: 16) != nil else {
            throw SiteError.message("虎牙防盗链缺少时间")
        }
        let seqId = uid + currentMillis
        let secretHash = Hashing.md5("\(seqId)|\(ctype)|\(platformId)")
        let calcUID = platformId == "103" ? uid : rotateUID(uid)
        guard let templateData = Data(base64Encoded: encodedFM),
              let template = String(data: templateData, encoding: .utf8),
              ["$0", "$1", "$2", "$3"].allSatisfy({ template.contains($0) }) else {
            throw SiteError.message("虎牙签名模板无效")
        }
        let secret = template
            .replacingOccurrences(of: "$0", with: "\(calcUID)")
            .replacingOccurrences(of: "$1", with: stream)
            .replacingOccurrences(of: "$2", with: secretHash)
            .replacingOccurrences(of: "$3", with: wsTimeRaw.lowercased())
        var result = original
        ["wsSecret", "seqid", "u", "uid", "uuid", "fm"].forEach { result.removeValue(forKey: $0) }
        result["wsSecret"] = Hashing.md5(secret)
        result["wsTime"] = wsTimeRaw.lowercased()
        result["seqid"] = "\(seqId)"
        result["ctype"] = ctype
        result["ver"] = "1"
        result["fs"] = original["fs"] ?? "bgct"
        result["t"] = platformId
        result["u"] = "\(calcUID)"
        return result.map { "\($0.key)=\($0.value)" }.joined(separator: "&")
    }

    private func anonymousUID() async throws -> Int {
        let login = AccountStore.shared.cookie(for: .huya)
        if let uid = Int(CookieSupport.value(login, name: "yyuid")), uid > 0 { return uid }
        if let uid = Int(CookieSupport.value(login, name: "udb_uid")), uid > 0 { return uid }
        if let cachedUID = withCacheLock({ viewerUID }) { return cachedUID }
        let json = try await HTTPClient.postJSON(
            "https://udblgn.huya.com/web/anonymousLogin",
            object: ["appId": 5002, "byPass": 3, "context": "", "version": "2.4", "data": [:] as [String: String]],
            headers: [
                "User-Agent": mobileUA,
                "Origin": "https://www.huya.com",
                "Referer": "https://www.huya.com/",
            ]
        )
        guard let uid = JSONBox.int(JSONBox.dict(JSONBox.dict(json)["data"])["uid"]), uid > 0 else {
            throw SiteError.message("虎牙匿名身份获取失败")
        }
        withCacheLock {
            viewerUID = uid
        }
        return uid
    }

    private func withCacheLock<T>(_ body: () -> T) -> T {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        return body()
    }

    private func rotateUID(_ value: Int) -> Int {
        let low = value & 0xffffffff
        let high = value - low
        let rotated = ((low << 8) | (low >> 24)) & 0xffffffff
        return high | rotated
    }

    private func queryMap(_ query: String) -> [String: String] {
        var result: [String: String] = [:]
        for pair in query.split(separator: "&") {
            let parts = pair.split(separator: "=", maxSplits: 1).map(String.init)
            guard let key = parts.first else { continue }
            let value = parts.count > 1 ? parts[1].removingPercentEncoding ?? parts[1] : ""
            result[key] = value
        }
        return result
    }

    private func replaceQuery(_ query: String, key: String, value: String?) -> String {
        var parts = query.split(separator: "&").map(String.init).filter { !$0.hasPrefix("\(key)=") }
        if let value { parts.append("\(key)=\(value)") }
        return parts.joined(separator: "&")
    }

    private func secure(_ base: String) -> String {
        guard var components = URLComponents(string: base), components.scheme == "http",
              let host = components.host, host == "huya.com" || host.hasSuffix(".huya.com") else {
            return base
        }
        components.scheme = "https"
        return components.string ?? base
    }

    private func gidString(_ value: Any?) -> String {
        if let number = value as? NSNumber { return number.intValue.description }
        if let text = value as? String { return text }
        if let map = value as? [String: Any] { return JSONBox.string(map["value"]).split(separator: ",").first.map(String.init) ?? "" }
        return ""
    }

    /// The room page embeds `stream: {...}` as one JSON object. A line-based
    /// regex stops at the first `}` and leaves trailing page text, which is
    /// not valid JSON. Brace matching keeps the whole object.
    private func jsonObject(in text: String, after marker: String) -> String? {
        guard let markerRange = text.range(of: marker) else { return nil }
        guard let start = text[markerRange.upperBound...].firstIndex(of: "{") else { return nil }
        var depth = 0
        var inString = false
        var escaped = false
        var index = start
        while index < text.endIndex {
            let character = text[index]
            if inString {
                if escaped {
                    escaped = false
                } else if character == "\\" {
                    escaped = true
                } else if character == "\"" {
                    inString = false
                }
            } else if character == "\"" {
                inString = true
            } else if character == "{" {
                depth += 1
            } else if character == "}" {
                depth -= 1
                if depth == 0 {
                    return String(text[start...index])
                }
            }
            index = text.index(after: index)
        }
        return nil
    }
}

private struct HuyaLine {
    var base: String
    var streamName: String
    var antiCode: String
    var isFLV: Bool
    var presenterUID: Int
    var cdnType: String
}

private struct HuyaRoomSnapshot {
    var room: LiveRoom
    var lines: [HuyaLine]
    var rates: [(name: String, bitRate: Int)]
    var fetchedAt: Date
    var usedForResolve: Bool = false
}

import Foundation

final class BilibiliSite: LiveSite {
    let platform: LivePlatform = .bilibili

    private let userAgent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/138.0.0.0 Safari/537.36"
    private let stateLock = NSLock()
    private var buvid3 = ""
    private var buvid4 = ""
    private var imgKey = ""
    private var subKey = ""
    private var wbiUpdatedAt: Date?
    private var accessId = ""
    private var accessIdUpdatedAt: Date?
    private var cachedPlayInfo: (roomId: String, qn: String, payload: [String: Any], fetchedAt: Date)?
    private var resolvedRoomMeta: [String: (realRoomId: String, ruid: String)] = [:]

    private let mixinTable = [
        46, 47, 18, 2, 53, 8, 23, 32, 15, 50, 10, 31, 58, 3, 45, 35, 27, 43, 5, 49,
        33, 9, 42, 19, 29, 28, 14, 39, 12, 38, 41, 13, 37, 48, 7, 16, 24, 55, 40, 61,
        26, 17, 0, 1, 60, 51, 30, 4, 22, 25, 54, 21, 56, 59, 6, 63, 57, 62, 11, 36,
        20, 34, 44, 52,
    ]

    func categories() async throws -> [LiveCategory] {
        let json = try await HTTPClient.getJSON(
            "https://api.live.bilibili.com/room/v1/Area/getList",
            query: ["need_entrance": "1", "parent_id": "0"],
            headers: try await headers()
        )
        return JSONBox.array(JSONBox.dict(json)["data"]).compactMap { item in
            let row = JSONBox.dict(item)
            let children = JSONBox.array(row["list"]).map { sub -> LiveArea in
                let area = JSONBox.dict(sub)
                return LiveArea(
                    platform: .bilibili,
                    areaId: JSONBox.string(area["id"]),
                    areaType: JSONBox.string(area["parent_id"]),
                    areaName: JSONBox.string(area["name"]),
                    typeName: JSONBox.string(area["parent_name"])
                )
            }
            return LiveCategory(id: JSONBox.string(row["id"]), name: JSONBox.string(row["name"]), platform: .bilibili, children: children)
        }
    }

    func recommend(page: Int) async throws -> [LiveRoom] {
        let json = try await HTTPClient.getJSON(
            "https://api.live.bilibili.com/room/v1/Area/getListByAreaID",
            query: ["areaId": "0", "sort": "online", "pageSize": "30", "page": "\(page)"],
            headers: try await headers()
        )
        return Self.parseAreaRooms(from: JSONBox.array(JSONBox.dict(json)["data"]), appendThumbSuffix: false)
    }

    func rooms(in area: LiveArea, page: Int) async throws -> [LiveRoom] {
        var primarySucceededEmpty = false
        let lightweightHeaders = [
            "User-Agent": userAgent,
            "Referer": "https://live.bilibili.com/",
        ]
        do {
            let json = try await HTTPClient.getJSON(
                "https://api.live.bilibili.com/room/v3/area/getRoomList",
                query: [
                    "platform": "web",
                    "parent_area_id": area.areaType,
                    "area_id": area.areaId,
                    "sort_type": "online",
                    "page": "\(page)",
                    "page_size": "30",
                ],
                headers: lightweightHeaders
            )
            let root = JSONBox.dict(json)
            let code = JSONBox.int(root["code"]) ?? -1
            if code == 0 {
                let list = JSONBox.array(JSONBox.dict(root["data"])["list"])
                let rooms = Self.parseAreaRooms(from: list, appendThumbSuffix: true)
                if !rooms.isEmpty || page > 1 {
                    return rooms
                }
                primarySucceededEmpty = true
            }
        } catch {
            // Fall back to the signed second/getList endpoint below.
        }

        let base = "https://api.live.bilibili.com/xlive/web-interface/v1/second/getList"
        for attempt in 0..<2 {
            let force = attempt > 0
            do {
                let webId = (try? await fetchAccessId(forceRefresh: force)) ?? ""
                var params: [String: String] = [
                    "platform": "web",
                    "parent_area_id": area.areaType,
                    "area_id": area.areaId,
                    "sort_type": "online",
                    "page": "\(page)",
                ]
                if !webId.isEmpty {
                    params["w_webid"] = webId
                }
                let url = try await signedURL(base: base, params: params, forceRefresh: force)
                let json = try await HTTPClient.getJSON(url, headers: try await headers())
                let root = JSONBox.dict(json)
                let code = JSONBox.int(root["code"]) ?? -1
                if code == 0 {
                    let list = JSONBox.array(JSONBox.dict(root["data"])["list"])
                    return Self.parseAreaRooms(from: list, appendThumbSuffix: true)
                }
                if attempt == 0 { continue }
                if primarySucceededEmpty { return [] }
                throw SiteError.message("哔哩哔哩分区加载失败（code \(code)）")
            } catch {
                if attempt == 0 { continue }
                if primarySucceededEmpty { return [] }
                throw error
            }
        }
        if primarySucceededEmpty { return [] }
        throw SiteError.message("哔哩哔哩分区加载失败")
    }

    func search(_ keyword: String, page: Int) async throws -> [LiveRoom] {
        let json = try await HTTPClient.getJSON(
            "https://api.bilibili.com/x/web-interface/search/type",
            query: [
                "context": "", "search_type": "live", "cover_type": "user_cover",
                "keyword": keyword, "page": "\(page)", "page_size": "30",
            ],
            headers: try await headers()
        )
        let result = JSONBox.dict(JSONBox.dict(JSONBox.dict(json)["data"])["result"])
        return JSONBox.array(result["live_room"]).map { item in
            let row = JSONBox.dict(item)
            let live = JSONBox.int(row["live_status"]) == 1
            return LiveRoom(
                platform: .bilibili,
                roomId: JSONBox.string(row["roomid"]),
                title: stripTags(JSONBox.string(row["title"])),
                nick: JSONBox.string(row["uname"]),
                cover: absolute(JSONBox.string(row["cover"])),
                avatar: absolute(JSONBox.string(row["uface"])),
                watching: JSONBox.string(row["online"]),
                area: JSONBox.string(row["cate_name"]),
                status: live ? .live : .offline
            )
        }
    }

    func detail(for room: LiveRoom) async throws -> LiveRoom {
        do {
            let info = try await roomInfo(room.roomId)
            let roomInfo = JSONBox.dict(info["room_info"])
            let anchor = JSONBox.dict(JSONBox.dict(info["anchor_info"])["base_info"])
            let status: LiveStatus
            switch JSONBox.int(roomInfo["live_status"]) {
            case 1: status = .live
            case 2: status = .carousel
            default: status = .offline
            }
            let realRoomIdRaw = JSONBox.string(roomInfo["room_id"])
            let realRoomId = realRoomIdRaw.isEmpty ? room.roomId : realRoomIdRaw
            let ruid = JSONBox.string(roomInfo["uid"])
            cacheRoomMeta(requestedRoomId: room.roomId, realRoomId: realRoomId, ruid: ruid)

            var watching = status == .live ? JSONBox.string(roomInfo["online"]) : ""
            var metric: AudienceMetricKind = .popularity
            if status == .live, Self.isDigits(realRoomId), Self.isDigits(ruid) {
                if case .updated(let snapshot) = await fetchOnlineAudience(realRoomId: realRoomId, ruid: ruid) {
                    watching = snapshot.text
                    metric = snapshot.metric
                }
            }
            return LiveRoom(
                platform: .bilibili,
                roomId: room.roomId,
                title: JSONBox.string(roomInfo["title"]),
                nick: JSONBox.string(anchor["uname"]),
                cover: JSONBox.string(roomInfo["cover"]),
                avatar: JSONBox.string(anchor["face"]),
                watching: watching,
                area: JSONBox.string(roomInfo["area_name"]),
                status: status,
                audienceMetric: metric
            )
        } catch {
            return try await roomInfoFallback(for: room)
        }
    }

    private func roomInfoFallback(for room: LiveRoom) async throws -> LiveRoom {
        let json = try await HTTPClient.getJSON(
            "https://api.live.bilibili.com/room/v1/Room/get_info",
            query: ["room_id": room.roomId],
            headers: [
                "User-Agent": userAgent,
                "Referer": "https://live.bilibili.com/",
            ]
        )
        let root = JSONBox.dict(json)
        let code = JSONBox.int(root["code"]) ?? -1
        guard code == 0 else {
            throw SiteError.message("哔哩哔哩房间信息失败（code \(code)）")
        }
        let data = JSONBox.dict(root["data"])
        guard !data.isEmpty else {
            throw SiteError.message("哔哩哔哩房间信息为空")
        }
        let status: LiveStatus
        switch JSONBox.int(data["live_status"]) {
        case 1: status = .live
        case 2: status = .carousel
        default: status = .offline
        }
        let cover = [
            JSONBox.string(data["user_cover"]),
            JSONBox.string(data["keyframe"]),
            room.cover,
        ].first { !$0.isEmpty } ?? ""
        let resolvedRoomId = JSONBox.string(data["room_id"])
        let realRoomId = resolvedRoomId.isEmpty ? room.roomId : resolvedRoomId
        let ruid = JSONBox.string(data["uid"])
        cacheRoomMeta(requestedRoomId: room.roomId, realRoomId: realRoomId, ruid: ruid)

        var watching = status == .live ? JSONBox.string(data["online"]) : ""
        var metric: AudienceMetricKind = .popularity
        if status == .live, Self.isDigits(realRoomId), Self.isDigits(ruid) {
            if case .updated(let snapshot) = await fetchOnlineAudience(realRoomId: realRoomId, ruid: ruid) {
                watching = snapshot.text
                metric = snapshot.metric
            }
        }
        return LiveRoom(
            platform: .bilibili,
            roomId: realRoomId,
            title: JSONBox.string(data["title"]),
            nick: room.nick,
            cover: cover,
            avatar: room.avatar,
            watching: watching,
            area: JSONBox.string(data["area_name"]),
            status: status,
            audienceMetric: metric
        )
    }

    func qualities(for room: LiveRoom) async throws -> [LiveQuality] {
        let payload = try await playInfo(roomId: room.roomId, qn: "0")
        var descriptions: [Int: String] = [:]
        for item in JSONBox.array(payload["g_qn_desc"]) {
            let row = JSONBox.dict(item)
            if let qn = JSONBox.int(row["qn"]), qn > 0 {
                let desc = JSONBox.string(row["desc"])
                descriptions[qn] = desc.isEmpty ? bilibiliQualityName(qn) : desc
            }
        }
        var accepted = Set<Int>()
        var currents: [Int] = []
        for candidate in codecPayloads(payload) {
            for raw in JSONBox.array(candidate.codec["accept_qn"]) {
                if let qn = JSONBox.int(raw), qn > 0 { accepted.insert(qn) }
            }
            if let current = JSONBox.int(candidate.codec["current_qn"]), current > 0 {
                accepted.insert(current)
                currents.append(current)
            }
        }
        // Unlogged rooms still advertise 原画 in accept_qn, but current_qn stays
        // at 超清. Keep only the tiers this session actually received.
        let granted = QualityPolicy.bilibiliGrantedQn(accept: Array(accepted), current: currents)
        if let highest = accepted.max(), highest > granted {
            let probed = try await playInfo(roomId: room.roomId, qn: "\(highest)")
            var probedCurrent: [Int] = []
            for candidate in codecPayloads(probed) {
                if let current = JSONBox.int(candidate.codec["current_qn"]), current > 0 {
                    probedCurrent.append(current)
                    accepted.insert(current)
                }
                for raw in JSONBox.array(candidate.codec["accept_qn"]) {
                    if let qn = JSONBox.int(raw), qn > 0 { accepted.insert(qn) }
                }
            }
            let probedGranted = QualityPolicy.bilibiliGrantedQn(accept: Array(accepted), current: probedCurrent)
            let finalGranted = max(granted, probedGranted)
            if finalGranted > 0 {
                withStateLock {
                    cachedPlayInfo = (room.roomId, "\(finalGranted)", probed, Date())
                }
            }
            return QualityPolicy.bilibiliQualities(
                accept: Array(accepted),
                grantedQn: finalGranted,
                descriptions: descriptions,
                name: bilibiliQualityName
            )
        }
        if granted > 0 {
            withStateLock {
                cachedPlayInfo = (room.roomId, "\(granted)", payload, Date())
            }
        }
        return QualityPolicy.bilibiliQualities(
            accept: Array(accepted),
            grantedQn: granted,
            descriptions: descriptions,
            name: bilibiliQualityName
        )
    }

    func refreshAudience(for room: LiveRoom) async -> AudienceRefreshResult {
        guard let cached = withStateLock({ resolvedRoomMeta[room.roomId] }) else {
            return .transientFailure
        }
        return await fetchOnlineAudience(realRoomId: cached.realRoomId, ruid: cached.ruid)
    }

    func resetSession() {
        withStateLock {
            buvid3 = ""
            buvid4 = ""
            imgKey = ""
            subKey = ""
            wbiUpdatedAt = nil
            accessId = ""
            accessIdUpdatedAt = nil
            cachedPlayInfo = nil
            resolvedRoomMeta.removeAll()
        }
    }

    private func cacheRoomMeta(requestedRoomId: String, realRoomId: String, ruid: String) {
        guard Self.isDigits(realRoomId), Self.isDigits(ruid) else { return }
        withStateLock {
            resolvedRoomMeta[realRoomId] = (realRoomId, ruid)
            if !requestedRoomId.isEmpty {
                resolvedRoomMeta[requestedRoomId] = (realRoomId, ruid)
            }
        }
    }

    private func lightweightRankHeaders() -> [String: String] {
        var result = [
            "User-Agent": userAgent,
            "Referer": "https://live.bilibili.com/",
            "Origin": "https://live.bilibili.com",
        ]
        let cookie = AccountStore.shared.cookie(for: .bilibili).trimmingCharacters(in: .whitespacesAndNewlines)
        if !cookie.isEmpty {
            result["Cookie"] = cookie
        }
        return result
    }

    private func fetchOnlineAudience(realRoomId: String, ruid: String) async -> AudienceRefreshResult {
        guard Self.isDigits(realRoomId), Self.isDigits(ruid) else {
            return .transientFailure
        }
        let rankHeaders = lightweightRankHeaders()
        do {
            let json = try await HTTPClient.getJSON(
                "https://api.live.bilibili.com/xlive/general-interface/v1/rank/getOnlineGoldRank",
                query: [
                    "roomId": realRoomId,
                    "ruid": ruid,
                    "page": "1",
                    "pageSize": "1",
                ],
                headers: rankHeaders,
                timeout: 4.5
            )
            let primary = Self.parseOnlineGoldRankResponse(json)
            switch primary {
            case .rateLimited:
                return .rateLimited
            case .updated(let snapshot):
                if snapshot.text != "0" {
                    return .updated(snapshot)
                }
                if let fallback = try? await HTTPClient.getJSON(
                    "https://api.live.bilibili.com/xlive/general-interface/v1/rank/queryContributionRank",
                    query: [
                        "room_id": realRoomId,
                        "ruid": ruid,
                        "page": "1",
                        "page_size": "1",
                        "type": "online_rank",
                        "switch": "contribution_rank",
                        "platform": "web",
                        "web_location": "444.8",
                    ],
                    headers: rankHeaders,
                    timeout: 4.5
                ), case .updated(let alt) = Self.parseContributionRankResponse(fallback),
                   !WatchingFormat.text(alt.text).isEmpty {
                    return .updated(alt)
                }
                return .updated(snapshot)
            case .transientFailure:
                break
            }
        } catch {
            if Self.isRateLimitError(error) {
                return .rateLimited
            }
        }

        do {
            let json = try await HTTPClient.getJSON(
                "https://api.live.bilibili.com/xlive/general-interface/v1/rank/queryContributionRank",
                query: [
                    "room_id": realRoomId,
                    "ruid": ruid,
                    "page": "1",
                    "page_size": "1",
                    "type": "online_rank",
                    "switch": "contribution_rank",
                    "platform": "web",
                    "web_location": "444.8",
                ],
                headers: rankHeaders,
                timeout: 4.5
            )
            return Self.parseContributionRankResponse(json)
        } catch {
            return Self.isRateLimitError(error) ? .rateLimited : .transientFailure
        }
    }

    static func strictNonNegativeInt(_ value: Any?) -> Int? {
        guard let value, !(value is NSNull) else { return nil }
        if value is Bool { return nil }
        if let intValue = value as? Int {
            return intValue >= 0 ? intValue : nil
        }
        if let number = value as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() { return nil }
            let doubleValue = number.doubleValue
            guard doubleValue.isFinite, doubleValue >= 0, doubleValue == floor(doubleValue),
                  doubleValue < Double(Int.max) else {
                return nil
            }
            return Int(doubleValue)
        }
        if let raw = value as? String {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard isDigits(trimmed), let intValue = Int(trimmed), intValue >= 0 else {
                return nil
            }
            return intValue
        }
        return nil
    }

    static func isRateLimitCode(_ code: Int) -> Bool {
        code == -352 || code == -412 || code == 412 || code == 429
    }

    static func isRateLimitError(_ error: Error) -> Bool {
        let message = error.localizedDescription
        return message.contains("HTTP 412") || message.contains("HTTP 429")
    }

    static func parseOnlineGoldRankResponse(_ json: Any) -> AudienceRefreshResult {
        let root = JSONBox.dict(json)
        let code = JSONBox.int(root["code"]) ?? -1
        if isRateLimitCode(code) { return .rateLimited }
        guard code == 0 else { return .transientFailure }
        let data = JSONBox.dict(root["data"])
        guard let count = strictNonNegativeInt(data["onlineNum"]) else {
            return .transientFailure
        }
        return .updated(AudienceSnapshot(text: String(count), metric: .online))
    }

    static func parseContributionRankResponse(_ json: Any) -> AudienceRefreshResult {
        let root = JSONBox.dict(json)
        let code = JSONBox.int(root["code"]) ?? -1
        if isRateLimitCode(code) { return .rateLimited }
        guard code == 0 else { return .transientFailure }
        let data = JSONBox.dict(root["data"])
        if let count = strictNonNegativeInt(data["count"]) {
            return .updated(AudienceSnapshot(text: String(count), metric: .online))
        }
        let countText = JSONBox.string(data["count_text"]).trimmingCharacters(in: .whitespacesAndNewlines)
        if !WatchingFormat.text(countText).isEmpty {
            return .updated(AudienceSnapshot(text: countText, metric: .online))
        }
        return .transientFailure
    }

    private static func isDigits(_ text: String) -> Bool {
        !text.isEmpty && text.allSatisfy { $0.isASCII && $0.isNumber }
    }

    func resolve(room: LiveRoom, quality: LiveQuality) async throws -> PlayResolution {
        let payload = try await playInfo(roomId: room.roomId, qn: quality.requestValue, allowCached: true)
        let requested = Int(quality.requestValue)
        var candidates: [(url: String, qn: Int, protocolName: String, format: String, codec: String)] = []
        for item in codecPayloads(payload) {
            guard let current = JSONBox.int(item.codec["current_qn"]), current > 0 else { continue }
            let base = JSONBox.string(item.codec["base_url"])
            guard !base.isEmpty else { continue }
            for raw in JSONBox.array(item.codec["url_info"]) {
                let info = JSONBox.dict(raw)
                let url = JSONBox.string(info["host"]) + base + JSONBox.string(info["extra"])
                guard url.hasPrefix("http") else { continue }
                candidates.append((url, current, item.protocolName, item.format, JSONBox.string(item.codec["codec_name"])))
            }
        }
        // Keep the highest acknowledged quality. Within that quality, keep every
        // line, including FLV. Dropping FLV would drop the source stream on rooms
        // whose highest tier is only published as FLV.
        candidates.sort { lhs, rhs in
            let leftMatch = lhs.qn == requested
            let rightMatch = rhs.qn == requested
            if leftMatch != rightMatch { return leftMatch && !rightMatch }
            if lhs.qn != rhs.qn { return lhs.qn > rhs.qn }
            let leftHTTP = lhs.protocolName == "http_stream"
            let rightHTTP = rhs.protocolName == "http_stream"
            if leftHTTP != rightHTTP { return leftHTTP && !rightHTTP }
            if formatRank(lhs.format) != formatRank(rhs.format) {
                return formatRank(lhs.format) < formatRank(rhs.format)
            }
            // Prefer official CDN edges over mcdn P2P/relay hosts for lower latency & stalls.
            let leftMCDN = Self.isMCDN(lhs.url)
            let rightMCDN = Self.isMCDN(rhs.url)
            if leftMCDN != rightMCDN { return !leftMCDN && rightMCDN }
            // Same highest qn & CDN class: prefer source AVC before server-reencoded HEVC
            // (matches pure_live _codecRank and avoids deep 600ms+ HEVC B-frame pyramids).
            let leftAVC = lhs.codec.lowercased().contains("avc") || lhs.codec.lowercased().contains("h264")
            let rightAVC = rhs.codec.lowercased().contains("avc") || rhs.codec.lowercased().contains("h264")
            if leftAVC != rightAVC { return leftAVC && !rightAVC }
            return false
        }
        guard let applied = candidates.first?.qn else {
            throw SiteError.message("哔哩哔哩没有返回可播放地址")
        }
        var seen = Set<String>()
        let playHeaders = [
            "User-Agent": userAgent,
            "Referer": "https://live.bilibili.com/",
        ]
        var flvCount = 0
        var hlsCount = 0
        let lines = candidates.compactMap { candidate -> PlayLine? in
            guard candidate.qn == applied, seen.insert(candidate.url).inserted else { return nil }
            let format = streamFormat(candidate.format, candidate.url)
            let codecLabel: String
            let loweredCodec = candidate.codec.lowercased()
            if loweredCodec.contains("hevc") || loweredCodec.contains("h265") {
                codecLabel = "HEVC"
            } else if loweredCodec.contains("av1") || loweredCodec.contains("av01") {
                codecLabel = "AV1"
            } else {
                codecLabel = "AVC"
            }
            let label: String
            if format == .flv {
                flvCount += 1
                let prefix = Self.isMCDN(candidate.url) ? "MCDN 备用 \(flvCount)" : "官方线路 \(flvCount)"
                label = "\(prefix) · \(codecLabel) FLV"
            } else {
                hlsCount += 1
                label = "HLS 备用 \(hlsCount) · \(codecLabel)"
            }
            return PlayLine(
                url: candidate.url,
                format: format,
                codec: candidate.codec.isEmpty ? nil : candidate.codec,
                headers: playHeaders,
                label: label
            )
        }
        let name = quality.name
        return PlayResolution(
            quality: quality,
            appliedQualityName: applied == requested ? name : bilibiliQualityName(applied),
            lines: lines
        )
    }

    static func isMCDN(_ url: String) -> Bool {
        url.lowercased().contains("mcdn")
    }

    private func playInfo(roomId: String, qn: String, allowCached: Bool = false) async throws -> [String: Any] {
        if allowCached {
            let hit: [String: Any]? = withStateLock {
                guard let cached = cachedPlayInfo,
                      cached.roomId == roomId,
                      cached.qn == qn,
                      Date().timeIntervalSince(cached.fetchedAt) < 8.0 else {
                    return nil
                }
                cachedPlayInfo = nil
                return cached.payload
            }
            if let hit { return hit }
        }
        let json = try await HTTPClient.getJSON(
            "https://api.live.bilibili.com/xlive/web-room/v2/index/getRoomPlayInfo",
            query: [
                "room_id": roomId,
                "protocol": "0,1",
                "format": "0,1,2",
                "codec": "0,1",
                "qn": qn,
                "platform": "web",
                "ptype": "8",
                "dolby": "5",
                "panorama": "1",
                "mask": "0",
                "no_playurl": "0",
            ],
            headers: try await headers()
        )
        let root = JSONBox.dict(json)
        guard JSONBox.int(root["code"]) == 0 else {
            throw SiteError.message("哔哩哔哩取流失败：\(JSONBox.string(root["message"]))")
        }
        let playurl = JSONBox.dict(JSONBox.dict(JSONBox.dict(root["data"])["playurl_info"])["playurl"])
        guard !playurl.isEmpty else { throw SiteError.message("哔哩哔哩播放信息为空") }
        withStateLock {
            cachedPlayInfo = (roomId, qn, playurl, Date())
        }
        return playurl
    }

    static func extractAccessId(from html: String) -> String? {
        let patterns = [
            #""access_id"\s*:\s*"([^"]+)""#,
            #"\\"access_id\\"\s*:\s*\\"(.*?)\\""#,
        ]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            let range = NSRange(html.startIndex..<html.endIndex, in: html)
            guard let match = regex.firstMatch(in: html, range: range),
                  match.numberOfRanges > 1,
                  let capture = Range(match.range(at: 1), in: html) else {
                continue
            }
            let cleaned = html[capture].replacingOccurrences(of: "\\", with: "")
            if !cleaned.isEmpty { return cleaned }
        }
        return nil
    }

    static func wbiEncode(_ value: String) -> String {
        let filtered = value.filter { !"!'()*".contains($0) }
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.~")
        return filtered.addingPercentEncoding(withAllowedCharacters: allowed) ?? filtered
    }

    static func parseAreaRooms(from list: [Any], appendThumbSuffix: Bool) -> [LiveRoom] {
        list.compactMap { item -> LiveRoom? in
            let row = JSONBox.dict(item)
            let roomIdRaw = JSONBox.string(row["roomid"])
            let roomId = roomIdRaw.isEmpty ? JSONBox.string(row["room_id"]) : roomIdRaw
            guard !roomId.isEmpty else { return nil }
            if row["live_status"] != nil, JSONBox.int(row["live_status"]) != 1 {
                return nil
            }
            let coverRaw = [
                JSONBox.string(row["cover"]),
                JSONBox.string(row["user_cover"]),
                JSONBox.string(row["system_cover"]),
            ].first { !$0.isEmpty } ?? ""
            let cover: String
            if appendThumbSuffix, !coverRaw.isEmpty, !coverRaw.contains("@"), !coverRaw.contains("?") {
                cover = coverRaw + "@400w.jpg"
            } else {
                cover = coverRaw
            }
            return LiveRoom(
                platform: .bilibili,
                roomId: roomId,
                title: JSONBox.string(row["title"]),
                nick: JSONBox.string(row["uname"]),
                cover: cover,
                avatar: JSONBox.string(row["face"]),
                watching: JSONBox.string(row["online"]),
                area: JSONBox.string(row["area_name"]),
                status: .live
            )
        }
    }

    private func withStateLock<T>(_ body: () -> T) -> T {
        stateLock.lock()
        defer { stateLock.unlock() }
        return body()
    }

    private func roomInfo(_ roomId: String) async throws -> [String: Any] {
        let base = "https://api.live.bilibili.com/xlive/web-room/v1/index/getInfoByRoom"
        var lastCode = -1
        for attempt in 0..<2 {
            let url = try await signedURL(base: base, params: ["room_id": roomId], forceRefresh: attempt > 0)
            let json = try await HTTPClient.getJSON(url, headers: try await headers())
            let root = JSONBox.dict(json)
            let code = JSONBox.int(root["code"]) ?? -1
            if code == 0 {
                return JSONBox.dict(root["data"])
            }
            lastCode = code
        }
        throw SiteError.message("哔哩哔哩房间信息失败（code \(lastCode)）")
    }

    private func headers() async throws -> [String: String] {
        var cached = withStateLock { (buvid3, buvid4) }
        if cached.0.isEmpty {
            let json = try await HTTPClient.getJSON(
                "https://api.bilibili.com/x/frontend/finger/spi",
                headers: ["User-Agent": userAgent, "Referer": "https://live.bilibili.com/"]
            )
            let data = JSONBox.dict(JSONBox.dict(json)["data"])
            let b3 = JSONBox.string(data["b_3"])
            let b4 = JSONBox.string(data["b_4"])
            withStateLock {
                buvid3 = b3
                buvid4 = b4
            }
            cached = (b3, b4)
        }
        let anonymous = "buvid3=\(cached.0);buvid4=\(cached.1);"
        let cookie = CookieSupport.merge(anonymous, AccountStore.shared.cookie(for: .bilibili))
        return [
            "User-Agent": userAgent,
            "Referer": "https://live.bilibili.com/",
            "Cookie": cookie,
        ]
    }

    private func fetchAccessId(forceRefresh: Bool = false) async throws -> String {
        if !forceRefresh {
            let cached = withStateLock { () -> String? in
                guard !accessId.isEmpty,
                      let updatedAt = accessIdUpdatedAt,
                      Date().timeIntervalSince(updatedAt) < 6 * 3600 else {
                    return nil
                }
                return accessId
            }
            if let cached { return cached }
        }
        let html = try await HTTPClient.getText("https://live.bilibili.com/lol", headers: try await headers())
        guard let extracted = Self.extractAccessId(from: html) else {
            return ""
        }
        withStateLock {
            accessId = extracted
            accessIdUpdatedAt = Date()
        }
        return extracted
    }

    private func signedURL(base: String, params inputParams: [String: String], forceRefresh: Bool = false) async throws -> String {
        let keys = try await refreshWBIIfNeeded(forceRefresh: forceRefresh)
        let combined = Array(keys.imgKey + keys.subKey)
        guard combined.count >= 64 else {
            throw SiteError.message("哔哩哔哩 WBI 密钥无效")
        }
        let mixin = String(mixinTable.map { combined[$0] }.prefix(32))
        var params = inputParams
        params["wts"] = "\(Int(Date().timeIntervalSince1970))"
        let encodedQuery = params.keys.sorted().map { key in
            "\(key)=\(Self.wbiEncode(params[key] ?? ""))"
        }.joined(separator: "&")
        let wRid = Hashing.md5(encodedQuery + mixin)
        return "\(base)?\(encodedQuery)&w_rid=\(wRid)"
    }

    private func refreshWBIIfNeeded(forceRefresh: Bool) async throws -> (imgKey: String, subKey: String) {
        if !forceRefresh {
            let cached = withStateLock { () -> (String, String)? in
                guard !imgKey.isEmpty, !subKey.isEmpty,
                      let updatedAt = wbiUpdatedAt,
                      Date().timeIntervalSince(updatedAt) < 6 * 3600 else {
                    return nil
                }
                return (imgKey, subKey)
            }
            if let cached { return cached }
        }
        let json = try await HTTPClient.getJSON("https://api.bilibili.com/x/web-interface/nav", headers: try await headers())
        let wbi = JSONBox.dict(JSONBox.dict(JSONBox.dict(json)["data"])["wbi_img"])
        let freshImg = keyName(JSONBox.string(wbi["img_url"]))
        let freshSub = keyName(JSONBox.string(wbi["sub_url"]))
        guard freshImg.count + freshSub.count >= 64 else {
            throw SiteError.message("哔哩哔哩 WBI 密钥无效")
        }
        withStateLock {
            imgKey = freshImg
            subKey = freshSub
            wbiUpdatedAt = Date()
        }
        return (freshImg, freshSub)
    }

    private func keyName(_ url: String) -> String {
        let file = url.split(separator: "/").last.map(String.init) ?? ""
        return file.split(separator: ".").first.map(String.init) ?? ""
    }

    private func codecPayloads(_ playurl: [String: Any]) -> [(codec: [String: Any], format: String, protocolName: String)] {
        var result: [( [String: Any], String, String)] = []
        for stream in JSONBox.array(playurl["stream"]) {
            let streamRow = JSONBox.dict(stream)
            let protocolName = JSONBox.string(streamRow["protocol_name"])
            for format in JSONBox.array(streamRow["format"]) {
                let formatRow = JSONBox.dict(format)
                let formatName = JSONBox.string(formatRow["format_name"])
                for codec in JSONBox.array(formatRow["codec"]) {
                    result.append((JSONBox.dict(codec), formatName, protocolName))
                }
            }
        }
        return result
    }

    private func formatRank(_ value: String) -> Int {
        switch value {
        case "flv": return 0
        case "ts": return 1
        case "fmp4": return 2
        default: return 3
        }
    }

    private func streamFormat(_ format: String, _ url: String) -> StreamFormat {
        let lowered = url.lowercased()
        if format == "flv" || lowered.contains(".flv") { return .flv }
        if format == "hls" || format == "fmp4" || lowered.contains(".m3u8") { return .hls }
        return .other
    }

    private func bilibiliQualityName(_ qn: Int) -> String {
        switch qn {
        case 30000: return "杜比"
        case 20000: return "4K"
        case 10000: return "原画"
        case 400: return "蓝光"
        case 250: return "超清"
        case 150: return "高清"
        case 80: return "流畅"
        default: return "清晰度 \(qn)"
        }
    }

    private func stripTags(_ text: String) -> String {
        text.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
    }

    private func absolute(_ url: String) -> String {
        if url.hasPrefix("//") { return "https:" + url }
        return url
    }
}

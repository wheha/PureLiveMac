import Foundation

final class BilibiliSite: LiveSite {
    let platform: LivePlatform = .bilibili

    private let userAgent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/138.0.0.0 Safari/537.36"
    private var buvid3 = ""
    private var buvid4 = ""
    private var imgKey = ""
    private var subKey = ""
    private var wbiUpdatedAt: Date?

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
        return JSONBox.array(JSONBox.dict(json)["data"]).map(roomFromList)
    }

    func rooms(in area: LiveArea, page: Int) async throws -> [LiveRoom] {
        let base = "https://api.live.bilibili.com/xlive/web-interface/v1/second/getList"
        let unsigned = "\(base)?platform=web&parent_area_id=\(area.areaType)&area_id=\(area.areaId)&sort_type=online&page=\(page)"
        let signed = try await wbiSign(unsigned)
        let json = try await HTTPClient.getJSON(base, query: signed, headers: try await headers())
        let list = JSONBox.array(JSONBox.dict(JSONBox.dict(json)["data"])["list"])
        return list.map { item in
            let row = JSONBox.dict(item)
            return LiveRoom(
                platform: .bilibili,
                roomId: JSONBox.string(row["roomid"]),
                title: JSONBox.string(row["title"]),
                nick: JSONBox.string(row["uname"]),
                cover: JSONBox.string(row["cover"]) + "@400w.jpg",
                avatar: JSONBox.string(row["face"]),
                watching: JSONBox.string(row["online"]),
                area: JSONBox.string(row["area_name"]),
                status: .live
            )
        }
    }

    func search(_ keyword: String, page: Int) async throws -> [LiveRoom] {
        // Default search is the UP / streamer name. Room-title search is kept
        // only as a secondary list after name hits.
        async let anchorsTask = searchAnchors(keyword, page: page)
        async let roomsTask = searchRoomsByTitle(keyword, page: page)
        let anchors = (try? await anchorsTask) ?? []
        let titleRooms = (try? await roomsTask) ?? []

        var titled: [String: LiveRoom] = [:]
        for room in titleRooms {
            titled[room.roomId] = room
        }

        var merged: [LiveRoom] = []
        var seen = Set<String>()
        for anchor in anchors {
            var room = titled[anchor.roomId] ?? anchor
            if room.title.isEmpty || room.cover.isEmpty {
                if let detailed = try? await detail(for: room) {
                    room = detailed
                }
            }
            if seen.insert(room.id).inserted {
                merged.append(room)
            }
        }
        for room in titleRooms where seen.insert(room.id).inserted {
            merged.append(room)
        }
        return SearchRanking.preferStreamerName(merged, keyword: keyword)
    }

    private func searchAnchors(_ keyword: String, page: Int) async throws -> [LiveRoom] {
        let json = try await HTTPClient.getJSON(
            "https://api.bilibili.com/x/web-interface/search/type",
            query: [
                "context": "", "search_type": "live_user", "cover_type": "user_cover",
                "keyword": keyword, "page": "\(page)", "page_size": "30",
            ],
            headers: try await headers()
        )
        return JSONBox.array(JSONBox.dict(JSONBox.dict(json)["data"])["result"]).compactMap { item in
            let row = JSONBox.dict(item)
            let roomId = JSONBox.string(row["roomid"])
            guard !roomId.isEmpty, roomId != "0" else { return nil }
            let live = JSONBox.int(row["live_status"]) == 1 || JSONBox.string(row["is_live"]) == "1"
                || (row["is_live"] as? Bool) == true
            let nick = stripTags(JSONBox.string(row["uname"]))
            return LiveRoom(
                platform: .bilibili,
                roomId: roomId,
                title: nick,
                nick: nick,
                cover: "",
                avatar: absolute(JSONBox.string(row["uface"])),
                watching: JSONBox.string(row["attentions"]),
                area: JSONBox.string(row["cate_name"]),
                status: live ? .live : .offline
            )
        }
    }

    private func searchRoomsByTitle(_ keyword: String, page: Int) async throws -> [LiveRoom] {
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
                nick: stripTags(JSONBox.string(row["uname"])),
                cover: absolute(JSONBox.string(row["cover"])),
                avatar: absolute(JSONBox.string(row["uface"])),
                watching: JSONBox.string(row["online"]),
                area: JSONBox.string(row["cate_name"]),
                status: live ? .live : .offline
            )
        }
    }

    func detail(for room: LiveRoom) async throws -> LiveRoom {
        let info = try await roomInfo(room.roomId)
        let roomInfo = JSONBox.dict(info["room_info"])
        let anchor = JSONBox.dict(JSONBox.dict(info["anchor_info"])["base_info"])
        let status: LiveStatus
        switch JSONBox.int(roomInfo["live_status"]) {
        case 1: status = .live
        case 2: status = .carousel
        default: status = .offline
        }
        return LiveRoom(
            platform: .bilibili,
            roomId: room.roomId,
            title: JSONBox.string(roomInfo["title"]),
            nick: JSONBox.string(anchor["uname"]),
            cover: JSONBox.string(roomInfo["cover"]),
            avatar: JSONBox.string(anchor["face"]),
            watching: JSONBox.string(roomInfo["online"]),
            area: JSONBox.string(roomInfo["area_name"]),
            status: status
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
            return QualityPolicy.bilibiliQualities(
                accept: Array(accepted),
                grantedQn: max(granted, probedGranted),
                descriptions: descriptions,
                name: bilibiliQualityName
            )
        }
        return QualityPolicy.bilibiliQualities(
            accept: Array(accepted),
            grantedQn: granted,
            descriptions: descriptions,
            name: bilibiliQualityName
        )
    }

    func resetSession() {
        buvid3 = ""
        buvid4 = ""
        imgKey = ""
        subKey = ""
        wbiUpdatedAt = nil
    }

    func resolve(room: LiveRoom, quality: LiveQuality) async throws -> PlayResolution {
        let payload = try await playInfo(roomId: room.roomId, qn: quality.requestValue)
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
            // Same highest qn: HEVC is the same 原画 tier, not a lower quality.
            let leftHEVC = lhs.codec.lowercased().contains("hevc") || lhs.codec.lowercased().contains("h265")
            let rightHEVC = rhs.codec.lowercased().contains("hevc") || rhs.codec.lowercased().contains("h265")
            if leftHEVC != rightHEVC { return leftHEVC && !rightHEVC }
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
        let lines = candidates.compactMap { candidate -> PlayLine? in
            guard candidate.qn == applied, seen.insert(candidate.url).inserted else { return nil }
            return PlayLine(
                url: candidate.url,
                format: streamFormat(candidate.format, candidate.url),
                codec: candidate.codec.isEmpty ? nil : candidate.codec,
                headers: playHeaders
            )
        }
        let name = quality.name
        return PlayResolution(
            quality: quality,
            appliedQualityName: applied == requested ? name : bilibiliQualityName(applied),
            lines: lines
        )
    }

    private func playInfo(roomId: String, qn: String) async throws -> [String: Any] {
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
        return playurl
    }

    private func roomInfo(_ roomId: String) async throws -> [String: Any] {
        let base = "https://api.live.bilibili.com/xlive/web-room/v1/index/getInfoByRoom"
        let signed = try await wbiSign("\(base)?room_id=\(roomId)")
        let json = try await HTTPClient.getJSON(base, query: signed, headers: try await headers())
        let root = JSONBox.dict(json)
        guard JSONBox.int(root["code"]) == 0 else {
            throw SiteError.message("哔哩哔哩房间信息失败")
        }
        return JSONBox.dict(root["data"])
    }

    private func headers() async throws -> [String: String] {
        if buvid3.isEmpty {
            let json = try await HTTPClient.getJSON(
                "https://api.bilibili.com/x/frontend/finger/spi",
                headers: ["User-Agent": userAgent, "Referer": "https://live.bilibili.com/"]
            )
            let data = JSONBox.dict(JSONBox.dict(json)["data"])
            buvid3 = JSONBox.string(data["b_3"])
            buvid4 = JSONBox.string(data["b_4"])
        }
        let anonymous = "buvid3=\(buvid3);buvid4=\(buvid4);"
        let cookie = CookieSupport.merge(anonymous, AccountStore.shared.cookie(for: .bilibili))
        return [
            "User-Agent": userAgent,
            "Referer": "https://live.bilibili.com/",
            "Cookie": cookie,
        ]
    }

    private func wbiSign(_ url: String) async throws -> [String: String] {
        try await refreshWBIIfNeeded()
        let mixin = String(mixinTable.map { Array(imgKey + subKey)[$0] }.prefix(32))
        var params = URLComponents(string: url)?.queryItems?.reduce(into: [String: String]()) { result, item in
            result[item.name] = item.value ?? ""
        } ?? [:]
        params["wts"] = "\(Int(Date().timeIntervalSince1970))"
        let filtered = params.keys.sorted().map { key -> String in
            let value = params[key]!.filter { !"!'()*".contains($0) }
            let encoded = value.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? value
            return "\(key)=\(encoded)"
        }.joined(separator: "&")
        params["w_rid"] = Hashing.md5(filtered + mixin)
        return params
    }

    private func refreshWBIIfNeeded() async throws {
        if !imgKey.isEmpty, let wbiUpdatedAt, Date().timeIntervalSince(wbiUpdatedAt) < 6 * 3600 { return }
        let json = try await HTTPClient.getJSON("https://api.bilibili.com/x/web-interface/nav", headers: try await headers())
        let wbi = JSONBox.dict(JSONBox.dict(JSONBox.dict(json)["data"])["wbi_img"])
        imgKey = keyName(JSONBox.string(wbi["img_url"]))
        subKey = keyName(JSONBox.string(wbi["sub_url"]))
        wbiUpdatedAt = Date()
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

    private func roomFromList(_ item: Any) -> LiveRoom {
        let row = JSONBox.dict(item)
        return LiveRoom(
            platform: .bilibili,
            roomId: JSONBox.string(row["roomid"]),
            title: JSONBox.string(row["title"]),
            nick: JSONBox.string(row["uname"]),
            cover: JSONBox.string(row["cover"]),
            avatar: JSONBox.string(row["face"]),
            watching: JSONBox.string(row["online"]),
            area: JSONBox.string(row["area_name"]),
            status: .live
        )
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

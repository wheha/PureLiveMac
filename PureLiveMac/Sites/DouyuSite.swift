import Foundation

final class DouyuSite: LiveSite {
    let platform: LivePlatform = .douyu

    private let userAgent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/128.0.0.0 Safari/537.36"
    /// Pure Live signs each process with a fresh 32-hex device id. The old
    /// fixed sample id is widely reused and is not what the original app sends.
    private let deviceId = DouyuSite.storedDeviceId()
    private var encryption: [String: Any] = [:]
    private var encryptionFetchedAt = 0

    func categories() async throws -> [LiveCategory] {
        let json = try await HTTPClient.getJSON("https://m.douyu.com/api/cate/list", headers: headers())
        let data = JSONBox.dict(JSONBox.dict(json)["data"])
        let children = JSONBox.array(data["cate2Info"])
        return JSONBox.array(data["cate1Info"]).map { item in
            let row = JSONBox.dict(item)
            let parentId = JSONBox.string(row["cate1Id"])
            let areas = children.compactMap { child -> LiveArea? in
                let area = JSONBox.dict(child)
                guard JSONBox.string(area["cate1Id"]) == parentId else { return nil }
                return LiveArea(
                    platform: .douyu,
                    areaId: JSONBox.string(area["cate2Id"]),
                    areaType: parentId,
                    areaName: JSONBox.string(area["cate2Name"]),
                    typeName: JSONBox.string(row["cate1Name"])
                )
            }
            return LiveCategory(id: parentId, name: JSONBox.string(row["cate1Name"]), platform: .douyu, children: areas)
        }
    }

    func recommend(page: Int) async throws -> [LiveRoom] {
        let json = try await HTTPClient.getJSON(
            "https://www.douyu.com/japi/weblist/apinc/allpage/6/\(page)",
            headers: headers()
        )
        return rooms(from: JSONBox.array(JSONBox.dict(JSONBox.dict(json)["data"])["rl"]))
    }

    func rooms(in area: LiveArea, page: Int) async throws -> [LiveRoom] {
        let json = try await HTTPClient.getJSON(
            "https://www.douyu.com/gapi/rkc/directory/mixList/2_\(area.areaId)/\(page)",
            headers: headers()
        )
        return rooms(from: JSONBox.array(JSONBox.dict(JSONBox.dict(json)["data"])["rl"]))
    }

    func search(_ keyword: String, page: Int) async throws -> [LiveRoom] {
        var requestHeaders = headers()
        requestHeaders["Referer"] = "https://www.douyu.com/search/"
        let json = try await HTTPClient.getJSON(
            "https://www.douyu.com/japi/search/api/searchShow",
            query: ["kw": keyword, "page": "\(page)", "pageSize": "30"],
            headers: requestHeaders
        )
        let root = JSONBox.dict(json)
        guard JSONBox.int(root["error"]) == 0 else {
            throw SiteError.message(JSONBox.string(root["msg"]))
        }
        let mapped = JSONBox.array(JSONBox.dict(root["data"])["relateShow"]).map { item in
            let row = JSONBox.dict(item)
            let live = JSONBox.int(row["isLive"]) == 1 && JSONBox.int(row["roomType"]) == 0
            return LiveRoom(
                platform: .douyu,
                roomId: JSONBox.string(row["rid"]),
                title: JSONBox.string(row["roomName"]),
                nick: JSONBox.string(row["nickName"]),
                cover: JSONBox.string(row["roomSrc"]),
                avatar: JSONBox.string(row["avatar"]),
                watching: JSONBox.string(row["hot"]),
                area: JSONBox.string(row["cateName"]),
                status: live ? .live : .offline
            )
        }
        return SearchRanking.preferStreamerName(mapped, keyword: keyword)
    }

    func detail(for room: LiveRoom) async throws -> LiveRoom {
        let json = try await HTTPClient.getJSON(
            "https://www.douyu.com/betard/\(room.roomId)",
            headers: [
                "Referer": "https://www.douyu.com/\(room.roomId)",
                "User-Agent": userAgent,
            ]
        )
        let info = JSONBox.dict(JSONBox.dict(json)["room"])
        let live = JSONBox.int(info["show_status"]) == 1 && JSONBox.int(info["videoLoop"]) != 1
        let hot = JSONBox.dict(info["room_biz_all"])["hot"]
        return LiveRoom(
            platform: .douyu,
            roomId: JSONBox.string(info["room_id"]).isEmpty ? room.roomId : JSONBox.string(info["room_id"]),
            title: JSONBox.string(info["room_name"]),
            nick: JSONBox.string(info["owner_name"]),
            cover: JSONBox.string(info["room_pic"]),
            avatar: JSONBox.string(info["avatar"]),
            watching: JSONBox.string(hot),
            area: JSONBox.string(info["second_lvl_name"]),
            status: live ? .live : .offline
        )
    }

    func qualities(for room: LiveRoom) async throws -> [LiveQuality] {
        let playData = try await requestPlayData(roomId: room.roomId, rate: -1, cdn: "")
        let rates = JSONBox.array(playData["multirates"]).compactMap { item -> (Int, String)? in
            let row = JSONBox.dict(item)
            guard let rate = JSONBox.int(row["rate"]) else { return nil }
            let name = JSONBox.string(row["name"])
            return (rate, name.isEmpty ? "清晰度 \(rate)" : name)
        }
        if rates.isEmpty {
            let rate = JSONBox.int(playData["rate"]) ?? 0
            return [LiveQuality(id: "\(rate)", name: "原画", sort: 1, requestValue: "\(rate)")]
        }
        // `multirates` is already ordered from source quality downward. The
        // numeric rate is an opaque code, so sorting by that number would put
        // a low tier above 原画. Unlogged rooms still list 原画, but the
        // applied rate is a lower tier such as 蓝光4M.
        return QualityPolicy.douyuQualities(rates: rates, appliedRate: JSONBox.int(playData["rate"]))
    }

    func resetSession() {
        encryption = [:]
        encryptionFetchedAt = 0
    }

    func resolve(room: LiveRoom, quality: LiveQuality) async throws -> PlayResolution {
        let playData = try await requestPlayData(roomId: room.roomId, rate: Int(quality.requestValue) ?? -1, cdn: "")
        var url = try playURL(from: playData)
        if url.contains("expire=300") && url.contains("fcdn=ws") {
            url += "&expire=0"
        }
        let applied = JSONBox.int(playData["rate"])
        let appliedName: String
        if let applied, "\(applied)" != quality.requestValue {
            appliedName = qualityName(for: applied, in: playData) ?? quality.name
        } else {
            appliedName = quality.name
        }
        let line = PlayLine(
            url: url,
            format: url.contains(".m3u8") ? .hls : .flv,
            codec: nil,
            headers: [
                "User-Agent": userAgent,
                "Referer": "https://www.douyu.com/\(room.roomId)",
                "Origin": "https://www.douyu.com",
            ]
        )
        return PlayResolution(quality: quality, appliedQualityName: appliedName, lines: [line])
    }

    private func requestPlayData(roomId: String, rate: Int, cdn: String) async throws -> [String: Any] {
        var lastError: Error?
        for attempt in 0..<2 {
            do {
                let body = try await signedBody(roomId: roomId, rate: rate, cdn: cdn, force: attempt > 0)
                let json = try await HTTPClient.postForm(
                    "https://www.douyu.com/lapi/live/getH5PlayV1/\(roomId)",
                    body: body,
                    headers: headers(roomId: roomId)
                )
                let root = JSONBox.dict(json)
                let code = JSONBox.int(root["error"]) ?? JSONBox.int(root["code"]) ?? -1
                guard code == 0 else {
                    throw SiteError.message("斗鱼取流失败：\(JSONBox.string(root["msg"]))")
                }
                return JSONBox.dict(root["data"])
            } catch {
                lastError = error
            }
        }
        throw lastError ?? SiteError.message("斗鱼取流失败")
    }

    private func signedBody(roomId: String, rate: Int, cdn: String, force: Bool) async throws -> String {
        try await refreshEncryption(force: force)
        let key = JSONBox.string(encryption["key"])
        let rand = JSONBox.string(encryption["rand_str"])
        let encTime = JSONBox.int(encryption["enc_time"]) ?? 0
        let timestamp = Int(Date().timeIntervalSince1970)
        let salt = JSONBox.int(encryption["is_special"]) == 1 ? "" : "\(roomId)\(timestamp)"
        var secret = rand
        for _ in 0..<encTime {
            secret = Hashing.md5(secret + key)
        }
        let auth = Hashing.md5(secret + key + salt)
        var components = URLComponents()
        components.queryItems = [
            URLQueryItem(name: "enc_data", value: JSONBox.string(encryption["enc_data"])),
            URLQueryItem(name: "tt", value: "\(timestamp)"),
            URLQueryItem(name: "did", value: playbackDeviceId()),
            URLQueryItem(name: "auth", value: auth),
            URLQueryItem(name: "cdn", value: cdn),
            URLQueryItem(name: "rate", value: "\(rate)"),
            URLQueryItem(name: "hevc", value: "0"),
            URLQueryItem(name: "fa", value: "0"),
            URLQueryItem(name: "ive", value: "0"),
            URLQueryItem(name: "ver", value: "Douyu_new"),
            URLQueryItem(name: "iar", value: "0"),
        ]
        return components.percentEncodedQuery ?? ""
    }

    private func refreshEncryption(force: Bool) async throws {
        let now = Int(Date().timeIntervalSince1970)
        if !force, !encryption.isEmpty, now - encryptionFetchedAt < 300 { return }
        let json = try await HTTPClient.getJSON(
            "https://www.douyu.com/wgapi/livenc/liveweb/websec/getEncryption",
            query: ["did": playbackDeviceId()],
            headers: headers()
        )
        let data = JSONBox.dict(JSONBox.dict(json)["data"])
        guard !JSONBox.string(data["key"]).isEmpty, !JSONBox.string(data["enc_data"]).isEmpty else {
            throw SiteError.message("斗鱼签名材料无效")
        }
        encryption = data
        encryptionFetchedAt = now
    }

    private func playURL(from data: [String: Any]) throws -> String {
        let live = JSONBox.string(data["rtmp_live"]).removingPercentEncoding ?? JSONBox.string(data["rtmp_live"])
        if isPlayable(live) { return live }
        for key in ["rtmp_url", "flv_url"] {
            let base = JSONBox.string(data[key])
            guard !base.isEmpty, !live.isEmpty else { continue }
            let combined = base.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/" + live.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            if isPlayable(combined) { return combined }
        }
        throw SiteError.message("斗鱼没有返回可播放地址")
    }

    private func qualityName(for rate: Int, in data: [String: Any]) -> String? {
        for item in JSONBox.array(data["multirates"]) {
            let row = JSONBox.dict(item)
            if JSONBox.int(row["rate"]) == rate {
                let name = JSONBox.string(row["name"])
                return name.isEmpty ? nil : name
            }
        }
        return nil
    }

    private func rooms(from list: [Any]) -> [LiveRoom] {
        list.compactMap { item in
            let row = JSONBox.dict(item)
            guard JSONBox.int(row["type"]) == 1 else { return nil }
            let avatar = JSONBox.string(row["av"])
            return LiveRoom(
                platform: .douyu,
                roomId: JSONBox.string(row["rid"]),
                title: JSONBox.string(row["rn"]),
                nick: JSONBox.string(row["nn"]),
                cover: JSONBox.string(row["rs16"]),
                avatar: avatar.hasPrefix("http") ? avatar : (avatar.isEmpty ? "" : "https://apic.douyucdn.cn/upload/\(avatar)_middle.jpg"),
                watching: JSONBox.string(row["ol"]),
                area: JSONBox.string(row["c2name"]),
                status: .live
            )
        }
    }

    private static func storedDeviceId() -> String {
        let key = "purelive.douyu.did"
        if let stored = UserDefaults.standard.string(forKey: key), stored.count == 32 {
            return stored
        }
        let generated = (0..<32).map { _ in String(Int.random(in: 0..<16), radix: 16) }.joined()
        UserDefaults.standard.set(generated, forKey: key)
        return generated
    }

    private func playbackDeviceId() -> String {
        let login = AccountStore.shared.cookie(for: .douyu)
        let loginDid = CookieSupport.value(login, name: "dy_did")
        if !loginDid.isEmpty { return loginDid }
        let acfDid = CookieSupport.value(login, name: "acf_did")
        return acfDid.isEmpty ? deviceId : acfDid
    }

    private func headers(roomId: String = "") -> [String: String] {
        let login = AccountStore.shared.cookie(for: .douyu)
        let did = playbackDeviceId()
        let anonymous = "dy_did=\(did); acf_did=\(did)"
        return [
            "Accept": "application/json, text/plain, */*",
            "Origin": "https://www.douyu.com",
            "Referer": roomId.isEmpty ? "https://www.douyu.com/" : "https://www.douyu.com/\(roomId)",
            "User-Agent": userAgent,
            "Cookie": CookieSupport.merge(anonymous, login),
        ]
    }

    private func isPlayable(_ value: String) -> Bool {
        guard let url = URL(string: value), let scheme = url.scheme else { return false }
        return ["http", "https"].contains(scheme) && url.host != nil
    }
}

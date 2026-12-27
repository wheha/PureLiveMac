import Foundation

final class DouyuSite: LiveSite {
    let platform: LivePlatform = .douyu

    private let userAgent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/128.0.0.0 Safari/537.36"
    /// Pure Live signs each process with a fresh 32-hex device id. The old
    /// fixed sample id is widely reused and is not what the original app sends.
    private let deviceId = DouyuSite.storedDeviceId()
    private let stateLock = NSLock()
    private var encryption: [String: Any] = [:]
    private var encryptionFetchedAt = 0
    private var cachedPlayData: (roomId: String, appliedRate: Int?, data: [String: Any], fetchedAt: Date)?

    func categories() async throws -> [LiveCategory] {
        let mobileHeaders = [
            "Accept": "application/json, text/plain, */*",
            "User-Agent": "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1",
        ]
        let json = try await HTTPClient.getJSON("https://m.douyu.com/api/cate/list", headers: mobileHeaders)
        let data = JSONBox.dict(JSONBox.dict(json)["data"])
        let children = JSONBox.array(data["cate2Info"])
        let categories = JSONBox.array(data["cate1Info"]).compactMap { item -> LiveCategory? in
            let row = JSONBox.dict(item)
            let parentId = JSONBox.string(row["cate1Id"])
            let parentName = JSONBox.string(row["cate1Name"])
            guard !parentId.isEmpty, !parentName.isEmpty else { return nil }
            let areas = children.compactMap { child -> LiveArea? in
                let area = JSONBox.dict(child)
                guard JSONBox.string(area["cate1Id"]) == parentId else { return nil }
                return LiveArea(
                    platform: .douyu,
                    areaId: JSONBox.string(area["cate2Id"]),
                    areaType: parentId,
                    areaName: JSONBox.string(area["cate2Name"]),
                    typeName: parentName
                )
            }
            return LiveCategory(id: parentId, name: parentName, platform: .douyu, children: areas)
        }
        return categories
    }

    func fetchSubCategories(for category: LiveCategory) async -> [LiveArea] {
        let json = try? await HTTPClient.getJSON(
            "https://www.douyu.com/japi/weblist/apinc/getC2List",
            query: [
                "shortName": category.name,
                "customClassId": category.id,
                "offset": "0",
                "limit": "200",
            ],
            headers: headers()
        )
        return JSONBox.array(JSONBox.dict(JSONBox.dict(json)["data"])["list"]).compactMap { item in
            let row = JSONBox.dict(item)
            let areaId = JSONBox.string(row["cid2"])
            let areaName = JSONBox.string(row["cname2"])
            guard !areaId.isEmpty, !areaName.isEmpty else { return nil }
            return LiveArea(
                platform: .douyu,
                areaId: areaId,
                areaType: category.id,
                areaName: areaName,
                typeName: category.name
            )
        }
    }

    func recommend(page: Int) async throws -> [LiveRoom] {
        let json = try await HTTPClient.getJSON(
            "https://www.douyu.com/japi/weblist/apinc/allpage/6/\(page)",
            headers: headers()
        )
        return Self.parseBrowseRooms(from: JSONBox.array(JSONBox.dict(JSONBox.dict(json)["data"])["rl"]))
    }

    func rooms(in area: LiveArea, page: Int) async throws -> [LiveRoom] {
        let json = try await HTTPClient.getJSON(
            "https://www.douyu.com/gapi/rkc/directory/mixList/2_\(area.areaId)/\(page)",
            headers: headers()
        )
        return Self.parseBrowseRooms(from: JSONBox.array(JSONBox.dict(JSONBox.dict(json)["data"])["rl"]))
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
        return JSONBox.array(JSONBox.dict(root["data"])["relateShow"]).map { item in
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
        guard !info.isEmpty else {
            throw SiteError.message("斗鱼房间信息为空")
        }
        let live = JSONBox.int(info["show_status"]) == 1 && JSONBox.int(info["videoLoop"]) != 1
        let hot = JSONBox.dict(info["room_biz_all"])["hot"]
        return LiveRoom(
            platform: .douyu,
            roomId: JSONBox.string(info["room_id"]).isEmpty ? room.roomId : JSONBox.string(info["room_id"]),
            title: JSONBox.string(info["room_name"]),
            nick: JSONBox.string(info["owner_name"]),
            cover: JSONBox.string(info["room_pic"]),
            avatar: JSONBox.string(info["avatar"]),
            watching: live ? JSONBox.string(hot) : "",
            area: JSONBox.string(info["second_lvl_name"]),
            status: live ? .live : .offline
        )
    }

    func qualities(for room: LiveRoom) async throws -> [LiveQuality] {
        let playData = try await requestPlayData(roomId: room.roomId, rate: -1, cdn: "")
        withStateLock {
            cachedPlayData = (room.roomId, JSONBox.int(playData["rate"]), playData, Date())
        }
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
        withStateLock {
            encryption = [:]
            encryptionFetchedAt = 0
            cachedPlayData = nil
        }
    }

    func resolve(room: LiveRoom, quality: LiveQuality) async throws -> PlayResolution {
        let requestedRate = Int(quality.requestValue) ?? -1
        let reusedPlayData: [String: Any]? = withStateLock {
            guard let cached = cachedPlayData,
                  cached.roomId == room.roomId,
                  Date().timeIntervalSince(cached.fetchedAt) < 8.0,
                  requestedRate == -1 || cached.appliedRate == requestedRate else {
                return nil
            }
            cachedPlayData = nil
            return cached.data
        }
        let playData: [String: Any]
        if let reusedPlayData {
            playData = reusedPlayData
        } else {
            playData = try await requestPlayData(roomId: room.roomId, rate: requestedRate, cdn: "")
        }
        let primaryURL = Self.patchDouyuExpiry(try playURL(from: playData))
        let applied = JSONBox.int(playData["rate"])
        let appliedName: String
        if let applied, "\(applied)" != quality.requestValue {
            appliedName = qualityName(for: applied, in: playData) ?? quality.name
        } else {
            appliedName = quality.name
        }
        let playHeaders = [
            "User-Agent": userAgent,
            "Referer": "https://www.douyu.com/\(room.roomId)",
            "Origin": "https://www.douyu.com",
        ]
        let primaryCDN = JSONBox.string(playData["rtmp_cdn"])
        let cdns = Self.prioritizeCDNs(Self.parseCDNs(from: playData))
        let primaryLabel = Self.cdnDisplayName(code: primaryCDN, in: cdns, index: 1, url: primaryURL)
        let primaryLine = PlayLine(
            url: primaryURL,
            format: primaryURL.lowercased().contains(".m3u8") ? .hls : .flv,
            codec: nil,
            headers: playHeaders,
            label: primaryLabel,
            leaseDuration: Self.leaseDuration(for: primaryURL)
        )
        var lines = [primaryLine]

        // Resolve up to 2 backup CDNs concurrently, keeping only those matching
        // the exact acknowledged rate cohort so 原画 is never silently downgraded.
        let backupCDNs = cdns.filter { $0.code != primaryCDN }.prefix(2)
        if !backupCDNs.isEmpty {
            let targetRate = applied ?? requestedRate
            let roomId = room.roomId
            let extras = await withTaskGroup(of: (Int, Bool, PlayLine?).self) { group in
                for (offset, entry) in backupCDNs.enumerated() {
                    group.addTask { [weak self] in
                        guard let self else { return (offset, false, nil) }
                        guard let data = try? await self.requestPlayData(roomId: roomId, rate: targetRate, cdn: entry.code),
                              let rawURL = try? self.playURL(from: data) else {
                            return (offset, false, nil)
                        }
                        if let applied, let extraRate = JSONBox.int(data["rate"]), extraRate != applied {
                            return (offset, false, nil)
                        }
                        let url = Self.patchDouyuExpiry(rawURL)
                        let isSCDN = entry.code.lowercased().hasPrefix("scdn")
                        let line = PlayLine(
                            url: url,
                            format: url.lowercased().contains(".m3u8") ? .hls : .flv,
                            codec: nil,
                            headers: playHeaders,
                            label: Self.cdnDisplayName(code: entry.code, in: cdns, index: offset + 2, url: url),
                            leaseDuration: Self.leaseDuration(for: url)
                        )
                        return (offset, isSCDN, line)
                    }
                }
                var collected: [(Int, Bool, PlayLine)] = []
                for await (offset, isSCDN, line) in group {
                    if let line { collected.append((offset, isSCDN, line)) }
                }
                return collected.sorted { $0.0 < $1.0 }.map { ($0.1, $0.2) }
            }
            var seen = Set(lines.map(\.url))
            if primaryCDN.lowercased().hasPrefix("scdn") {
                var preferred: [PlayLine] = []
                var fallback: [PlayLine] = []
                for (isSCDN, line) in extras where seen.insert(line.url).inserted {
                    if isSCDN {
                        fallback.append(line)
                    } else {
                        preferred.append(line)
                    }
                }
                if !preferred.isEmpty {
                    lines = preferred + [primaryLine] + fallback
                } else {
                    lines.append(contentsOf: fallback)
                }
            } else {
                for (_, line) in extras where seen.insert(line.url).inserted {
                    lines.append(line)
                }
            }
        }

        return PlayResolution(quality: quality, appliedQualityName: appliedName, lines: lines)
    }

    static func patchDouyuExpiry(_ url: String) -> String {
        if url.contains("expire=300") && url.contains("fcdn=ws") && !url.contains("expire=0") {
            return url + "&expire=0"
        }
        return url
    }

    static func leaseDuration(for url: String) -> TimeInterval? {
        guard let components = URLComponents(string: url),
              let items = components.queryItems else {
            return nil
        }
        // Check original non-zero expire value first (before any &expire=0 patch).
        let expires = items.filter { $0.name.lowercased() == "expire" }.compactMap { Int($0.value ?? "") }
        guard let positiveExpire = expires.first(where: { $0 >= 60 }) else {
            return nil
        }
        let renewSeconds = max(positiveExpire - 45, (positiveExpire * 3) / 4)
        return TimeInterval(renewSeconds)
    }

    static func prioritizeCDNs(_ cdns: [(code: String, name: String)]) -> [(code: String, name: String)] {
        var regular: [(code: String, name: String)] = []
        var scdn: [(code: String, name: String)] = []
        for entry in cdns {
            if entry.code.lowercased().hasPrefix("scdn") {
                scdn.append(entry)
            } else {
                regular.append(entry)
            }
        }
        return regular + scdn
    }

    static func parseCDNs(from playData: [String: Any]) -> [(code: String, name: String)] {
        var seen = Set<String>()
        return JSONBox.array(playData["cdnsWithName"]).compactMap { item in
            let row = JSONBox.dict(item)
            let code = JSONBox.string(row["cdn"]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !code.isEmpty, seen.insert(code).inserted else { return nil }
            let name = JSONBox.string(row["name"]).trimmingCharacters(in: .whitespacesAndNewlines)
            return (code: code, name: name.isEmpty ? code : name)
        }
    }

    private static func cdnDisplayName(code: String, in cdns: [(code: String, name: String)], index: Int, url: String) -> String {
        let format = url.lowercased().contains(".m3u8") ? "HLS" : "FLV"
        if let found = cdns.first(where: { $0.code == code }) {
            return "\(found.name) · \(format)"
        }
        return "线路 \(index) · \(format)"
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
        let enc = try await refreshEncryption(force: force)
        let key = JSONBox.string(enc["key"])
        let rand = JSONBox.string(enc["rand_str"])
        let encTime = JSONBox.int(enc["enc_time"]) ?? 0
        let timestamp = Int(Date().timeIntervalSince1970)
        let salt = JSONBox.int(enc["is_special"]) == 1 ? "" : "\(roomId)\(timestamp)"
        var secret = rand
        for _ in 0..<encTime {
            secret = Hashing.md5(secret + key)
        }
        let auth = Hashing.md5(secret + key + salt)
        var components = URLComponents()
        components.queryItems = [
            URLQueryItem(name: "enc_data", value: JSONBox.string(enc["enc_data"])),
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

    private func refreshEncryption(force: Bool) async throws -> [String: Any] {
        let now = Int(Date().timeIntervalSince1970)
        if !force, let cached = withStateLock({ () -> [String: Any]? in
            guard !encryption.isEmpty, now - encryptionFetchedAt < 300 else { return nil }
            return encryption
        }) {
            return cached
        }
        let json = try await HTTPClient.getJSON(
            "https://www.douyu.com/wgapi/livenc/liveweb/websec/getEncryption",
            query: ["did": playbackDeviceId()],
            headers: headers()
        )
        let data = JSONBox.dict(JSONBox.dict(json)["data"])
        guard !JSONBox.string(data["key"]).isEmpty, !JSONBox.string(data["enc_data"]).isEmpty else {
            throw SiteError.message("斗鱼签名材料无效")
        }
        withStateLock {
            encryption = data
            encryptionFetchedAt = now
        }
        return data
    }

    private func withStateLock<T>(_ body: () -> T) -> T {
        stateLock.lock()
        defer { stateLock.unlock() }
        return body()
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

    static func parseBrowseRooms(from list: [Any]) -> [LiveRoom] {
        list.compactMap { item -> LiveRoom? in
            let row = JSONBox.dict(item)
            guard JSONBox.int(row["type"]) == 1 else { return nil }
            let roomId = JSONBox.string(row["rid"])
            guard !roomId.isEmpty else { return nil }
            if row["videoLoop"] != nil, JSONBox.int(row["videoLoop"]) == 1 {
                return nil
            }
            if row["show_status"] != nil, JSONBox.int(row["show_status"]) != 1 {
                return nil
            }
            if let rsst = JSONBox.int(row["rsst"]) {
                // allpage marks videoLoop == 1 replay rooms with rsst == 3005; rsst 0 and 3006 remain live.
                guard rsst != 3005 else { return nil }
            } else {
                // mixList category responses omit rsst and mark videoLoop == 1 rooms with rst == 3.
                guard JSONBox.int(row["rst"]) != 3 else { return nil }
            }
            let avatar = JSONBox.string(row["av"])
            return LiveRoom(
                platform: .douyu,
                roomId: roomId,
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

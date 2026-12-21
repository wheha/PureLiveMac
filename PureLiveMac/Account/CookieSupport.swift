import Foundation

enum CookieSupport {
    static func parse(_ header: String) -> [String: String] {
        var result: [String: String] = [:]
        for part in header.split(separator: ";") {
            let item = part.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let index = item.firstIndex(of: "=") else { continue }
            let name = String(item[..<index]).trimmingCharacters(in: .whitespaces)
            let value = String(item[item.index(after: index)...]).trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else { continue }
            result[name] = value
        }
        return result
    }

    static func header(from cookies: [String: String]) -> String {
        cookies.keys.sorted().compactMap { key in
            guard let value = cookies[key], !value.isEmpty else { return nil }
            return "\(key)=\(value)"
        }.joined(separator: "; ")
    }

    static func merge(_ base: String, _ extra: String) -> String {
        var cookies = parse(base)
        for (key, value) in parse(extra) where !value.isEmpty {
            cookies[key] = value
        }
        return header(from: cookies)
    }

    static func value(_ header: String, name: String) -> String {
        parse(header)[name] ?? ""
    }

    static func setCookiePairs(from response: HTTPURLResponse) -> [String: String] {
        var cookies: [String: String] = [:]
        let fields = response.allHeaderFields
        var blobs: [String] = []
        for (key, value) in fields {
            guard String(describing: key).lowercased() == "set-cookie" else { continue }
            if let lines = value as? [String] {
                blobs.append(contentsOf: lines)
            } else {
                blobs.append(String(describing: value))
            }
        }
        if blobs.isEmpty, let combined = response.value(forHTTPHeaderField: "Set-Cookie") {
            blobs.append(combined)
        }
        for blob in blobs {
            for piece in splitSetCookie(blob) {
                let first = piece.split(separator: ";", maxSplits: 1).first.map(String.init) ?? piece
                guard let index = first.firstIndex(of: "=") else { continue }
                let name = String(first[..<index]).trimmingCharacters(in: .whitespaces)
                let value = String(first[first.index(after: index)...]).trimmingCharacters(in: .whitespaces)
                if !name.isEmpty, !value.isEmpty {
                    cookies[name] = value
                }
            }
        }
        return cookies
    }

    static func cookies(from url: URL) -> [String: String] {
        guard let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return [:] }
        var cookies: [String: String] = [:]
        for item in items {
            guard let value = item.value, !value.isEmpty else { continue }
            cookies[item.name] = value
        }
        return cookies
    }

    static func looksLoggedIn(_ platform: LivePlatform, cookie: String) -> Bool {
        let jar = parse(cookie)
        switch platform {
        case .bilibili:
            return !(jar["SESSDATA"] ?? "").isEmpty
        case .douyu:
            return !(jar["acf_auth"] ?? "").isEmpty || !(jar["acf_uid"] ?? "").isEmpty
        case .huya:
            let uid = Int(jar["yyuid"] ?? jar["udb_uid"] ?? "") ?? 0
            return uid > 0
        case .douyin:
            return !(jar["sessionid"] ?? "").isEmpty || !(jar["sessionid_ss"] ?? "").isEmpty || !(jar["sid_guard"] ?? "").isEmpty
        }
    }

    static func displayName(_ platform: LivePlatform, cookie: String, fallback: String = "") -> String {
        if !fallback.isEmpty { return fallback }
        let jar = parse(cookie)
        switch platform {
        case .bilibili:
            let uid = jar["DedeUserID"] ?? ""
            return uid.isEmpty ? "已登录" : "UID \(uid)"
        case .douyu:
            let uid = jar["acf_uid"] ?? jar["acf_username"] ?? ""
            return uid.isEmpty ? "已登录" : uid
        case .huya:
            let uid = jar["yyuid"] ?? jar["udb_uid"] ?? ""
            return uid.isEmpty ? "已登录" : "UID \(uid)"
        case .douyin:
            return "已登录"
        }
    }

    /// Strip credential values before any diagnostic text is shown or stored.
    static func redacted(_ text: String) -> String {
        var result = text
        let names = [
            "SESSDATA", "bili_jct", "DedeUserID", "acf_auth", "acf_uid", "acf_stk",
            "LTP0", "yyuid", "udb_uid", "udb_oar", "sessionid", "sessionid_ss", "sid_guard", "sid_tt",
        ]
        for name in names {
            let pattern = "\(name)=([^;\\s]+)"
            result = result.replacingOccurrences(of: pattern, with: "\(name)=***", options: .regularExpression)
        }
        return result
    }

    private static func splitSetCookie(_ blob: String) -> [String] {
        // URLSession may join Set-Cookie values with commas. Split only when the
        // next token looks like another cookie assignment.
        var parts: [String] = []
        var current = ""
        let tokens = blob.components(separatedBy: ",")
        for (index, token) in tokens.enumerated() {
            if index == 0 {
                current = token
                continue
            }
            let trimmed = token.trimmingCharacters(in: .whitespaces)
            if trimmed.contains("="), !trimmed.lowercased().hasPrefix("expires=") {
                parts.append(current)
                current = token
            } else {
                current += "," + token
            }
        }
        if !current.isEmpty { parts.append(current) }
        return parts
    }
}

enum QualityPolicy {
    static func bilibiliQualities(accept: [Int], grantedQn: Int, descriptions: [Int: String], name: (Int) -> String) -> [LiveQuality] {
        let granted = grantedQn > 0 ? grantedQn : (accept.max() ?? 0)
        let usable = accept.filter { $0 > 0 && (granted == 0 || $0 <= granted) }
        let source = usable.isEmpty ? accept.filter { $0 > 0 } : usable
        return Array(Set(source)).sorted(by: >).map { qn in
            LiveQuality(id: "\(qn)", name: descriptions[qn] ?? name(qn), sort: qn, requestValue: "\(qn)")
        }
    }

    static func bilibiliGrantedQn(accept: [Int], current: [Int]) -> Int {
        if let granted = current.filter({ $0 > 0 }).max() { return granted }
        return accept.max() ?? 0
    }

    /// `rates` is already ordered from source quality downward. Unlogged
    /// requests for 原画 currently come back as a lower applied rate.
    static func douyuQualities(rates: [(rate: Int, name: String)], appliedRate: Int?) -> [LiveQuality] {
        guard !rates.isEmpty else { return [] }
        let sliced: [(rate: Int, name: String)]
        if let appliedRate, let index = rates.firstIndex(where: { $0.rate == appliedRate }) {
            sliced = Array(rates[index...])
        } else {
            sliced = rates
        }
        return sliced.enumerated().map { index, item in
            LiveQuality(id: "\(item.rate)", name: item.name, sort: sliced.count - index, requestValue: "\(item.rate)")
        }
    }

    static func huyaQualities(rates: [(name: String, bitRate: Int)], loggedIn: Bool) -> [LiveQuality] {
        var unique: [Int: String] = [:]
        for rate in rates where rate.bitRate >= 0 {
            if !loggedIn, rate.name.contains("4K") { continue }
            if unique[rate.bitRate] == nil { unique[rate.bitRate] = rate.name }
        }
        return unique.map { bitRate, name in
            LiveQuality(
                id: "\(bitRate)",
                name: name,
                sort: bitRate == 0 ? 1 << 30 : bitRate,
                requestValue: "\(bitRate)"
            )
        }.sorted { $0.sort > $1.sort }
    }

    static func highestPlayable(in qualities: [LiveQuality]) -> LiveQuality? {
        SiteRegistry.highestQuality(in: qualities)
    }
}

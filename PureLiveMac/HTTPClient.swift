import Foundation
import CryptoKit
import zlib

enum HTTPClient {
    static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 20
        config.httpAdditionalHeaders = ["Accept": "*/*"]
        return URLSession(configuration: config)
    }()

    static func getJSON(_ url: String, query: [String: String] = [:], headers: [String: String] = [:], timeout: TimeInterval? = nil) async throws -> Any {
        let data = try await getData(url, query: query, headers: headers, timeout: timeout)
        return try JSONSerialization.jsonObject(with: data)
    }

    static func getText(_ url: String, query: [String: String] = [:], headers: [String: String] = [:]) async throws -> String {
        let data = try await getData(url, query: query, headers: headers)
        guard let text = String(data: data, encoding: .utf8) else {
            throw SiteError.message("响应不是文本")
        }
        return text
    }

    static func getData(_ url: String, query: [String: String] = [:], headers: [String: String] = [:], timeout: TimeInterval? = nil) async throws -> Data {
        let (data, _) = try await getResponse(url, query: query, headers: headers, timeout: timeout)
        return data
    }

    static func getResponse(_ url: String, query: [String: String] = [:], headers: [String: String] = [:], timeout: TimeInterval? = nil) async throws -> (Data, HTTPURLResponse) {
        var components = URLComponents(string: url)!
        if !query.isEmpty {
            components.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
        }
        var request = URLRequest(url: components.url!)
        if let timeout {
            request.timeoutInterval = timeout
        }
        headers.forEach { request.setValue($0.value, forHTTPHeaderField: $0.key) }
        let (data, response) = try await session.data(for: request)
        let body = Gzip.maybeDecompress(data)
        try throwIfNeeded(response, data: body)
        guard let http = response as? HTTPURLResponse else {
            throw SiteError.message("响应不是 HTTP")
        }
        return (body, http)
    }

    static func postForm(_ url: String, body: String, headers: [String: String] = [:]) async throws -> Any {
        var request = URLRequest(url: URL(string: url)!)
        request.httpMethod = "POST"
        request.httpBody = Data(body.utf8)
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        headers.forEach { request.setValue($0.value, forHTTPHeaderField: $0.key) }
        let (data, response) = try await session.data(for: request)
        let payload = Gzip.maybeDecompress(data)
        try throwIfNeeded(response, data: payload)
        return try JSONSerialization.jsonObject(with: payload)
    }

    static func postJSON(_ url: String, object: Any, headers: [String: String] = [:]) async throws -> Any {
        var request = URLRequest(url: URL(string: url)!)
        request.httpMethod = "POST"
        request.httpBody = try JSONSerialization.data(withJSONObject: object)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        headers.forEach { request.setValue($0.value, forHTTPHeaderField: $0.key) }
        let (data, response) = try await session.data(for: request)
        let body = Gzip.maybeDecompress(data)
        try throwIfNeeded(response, data: body)
        return try JSONSerialization.jsonObject(with: body)
    }

    private static func throwIfNeeded(_ response: URLResponse, data: Data) throws {
        guard let http = response as? HTTPURLResponse else { return }
        guard (200..<300).contains(http.statusCode) else {
            let snippet = CookieSupport.redacted(String(data: data.prefix(180), encoding: .utf8) ?? "")
            throw SiteError.message("HTTP \(http.statusCode) \(snippet)")
        }
    }
}

enum Gzip {
    static func maybeDecompress(_ data: Data) -> Data {
        guard data.count >= 2,
              data[data.startIndex] == 0x1f,
              data[data.index(after: data.startIndex)] == 0x8b else {
            return data
        }
        return decompress(data) ?? data
    }

    private static func decompress(_ data: Data) -> Data? {
        var stream = z_stream()
        var status = inflateInit2_(&stream, 15 + 32, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
        guard status == Z_OK else { return nil }
        defer { inflateEnd(&stream) }

        let chunk = 64 * 1024
        var output = Data()
        var buffer = [UInt8](repeating: 0, count: chunk)
        let finished = data.withUnsafeBytes { raw -> Bool in
            guard let base = raw.bindMemory(to: Bytef.self).baseAddress else { return false }
            stream.next_in = UnsafeMutablePointer(mutating: base)
            stream.avail_in = uInt(data.count)
            repeat {
                let produced = buffer.withUnsafeMutableBytes { out -> Int in
                    stream.next_out = out.bindMemory(to: Bytef.self).baseAddress
                    stream.avail_out = uInt(chunk)
                    status = inflate(&stream, Z_NO_FLUSH)
                    return chunk - Int(stream.avail_out)
                }
                if produced > 0 {
                    output.append(contentsOf: buffer.prefix(produced))
                }
                if status == Z_STREAM_END { return true }
                if status != Z_OK { return false }
            } while stream.avail_in > 0 || stream.avail_out == 0
            return status == Z_STREAM_END
        }
        return finished ? output : nil
    }
}

enum Hashing {
    static func md5(_ text: String) -> String {
        Insecure.MD5.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

enum JSONBox {
    static func dict(_ value: Any?) -> [String: Any] {
        value as? [String: Any] ?? [:]
    }

    static func array(_ value: Any?) -> [Any] {
        value as? [Any] ?? []
    }

    static func string(_ value: Any?) -> String {
        if let value = value as? String { return decodeHTML(value) }
        if let value = value as? NSNumber { return value.stringValue }
        if value == nil || value is NSNull { return "" }
        return decodeHTML(String(describing: value!))
    }

    static func decodeHTML(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
    }

    static func int(_ value: Any?) -> Int? {
        if let value = value as? Int { return value }
        if let value = value as? NSNumber { return value.intValue }
        if let value = value as? String { return Int(value) }
        return nil
    }
}

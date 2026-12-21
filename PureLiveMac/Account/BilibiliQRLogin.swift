import AppKit
import CoreImage.CIFilterBuiltins
import Foundation

enum BilibiliQRLogin {
    struct Ticket {
        var key: String
        var url: String
        var image: NSImage?
    }

    enum PollState {
        case waiting
        case scanned
        case expired
        case success(cookie: String)
        case failed(String)
    }

    static func generate() async throws -> Ticket {
        let (data, _) = try await HTTPClient.getResponse(
            "https://passport.bilibili.com/x/passport-login/web/qrcode/generate",
            headers: [
                "User-Agent": userAgent,
                "Referer": "https://www.bilibili.com/",
            ]
        )
        let json = try JSONSerialization.jsonObject(with: data)
        let payload = JSONBox.dict(JSONBox.dict(json)["data"])
        let key = JSONBox.string(payload["qrcode_key"])
        let url = JSONBox.string(payload["url"])
        guard !key.isEmpty, !url.isEmpty else {
            throw SiteError.message("哔哩哔哩二维码生成失败")
        }
        return Ticket(key: key, url: url, image: qrImage(from: url))
    }

    static func poll(key: String) async throws -> PollState {
        let (data, response) = try await HTTPClient.getResponse(
            "https://passport.bilibili.com/x/passport-login/web/qrcode/poll",
            query: ["qrcode_key": key],
            headers: [
                "User-Agent": userAgent,
                "Referer": "https://www.bilibili.com/",
            ]
        )
        let json = try JSONSerialization.jsonObject(with: data)
        let payload = JSONBox.dict(JSONBox.dict(json)["data"])
        let code = JSONBox.int(payload["code"]) ?? -1
        switch code {
        case 86101: return .waiting
        case 86090: return .scanned
        case 86038: return .expired
        case 0:
            var cookies = CookieSupport.setCookiePairs(from: response)
            if (cookies["SESSDATA"] ?? "").isEmpty {
                let jump = JSONBox.string(payload["url"])
                cookies.merge(try await cookiesFromLoginURL(jump)) { _, new in new }
            }
            let header = CookieSupport.header(from: cookies)
            guard CookieSupport.looksLoggedIn(.bilibili, cookie: header) else {
                return .failed("登录成功但没有拿到会话")
            }
            return .success(cookie: header)
        default:
            return .failed(JSONBox.string(payload["message"]).isEmpty ? "扫码登录失败" : JSONBox.string(payload["message"]))
        }
    }

    private static func cookiesFromLoginURL(_ raw: String) async throws -> [String: String] {
        guard let url = URL(string: raw), !raw.isEmpty else { return [:] }
        var cookies = CookieSupport.cookies(from: url)
        if !(cookies["SESSDATA"] ?? "").isEmpty { return cookies }
        let (_, response) = try await HTTPClient.getResponse(
            raw,
            headers: [
                "User-Agent": userAgent,
                "Referer": "https://passport.bilibili.com/",
            ]
        )
        cookies.merge(CookieSupport.setCookiePairs(from: response)) { _, new in new }
        return cookies
    }

    private static func qrImage(from text: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        let representation = NSCIImageRep(ciImage: scaled)
        let image = NSImage(size: representation.size)
        image.addRepresentation(representation)
        return image
    }

    private static let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 14_0) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/138.0.0.0 Safari/537.36"
}

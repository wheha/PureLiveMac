import SwiftUI
import WebKit

struct LoginWebView: NSViewRepresentable {
    let url: URL
    var onCookies: ([HTTPCookie]) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onCookies: onCookies)
    }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: .zero, configuration: config)
        view.navigationDelegate = context.coordinator
        view.load(URLRequest(url: url))
        context.coordinator.startPolling(view)
        return view
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {
        context.coordinator.onCookies = onCookies
    }

    static func dismantleNSView(_ nsView: WKWebView, coordinator: Coordinator) {
        coordinator.stop()
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var onCookies: ([HTTPCookie]) -> Void
        private var timer: Timer?

        init(onCookies: @escaping ([HTTPCookie]) -> Void) {
            self.onCookies = onCookies
        }

        func startPolling(_ view: WKWebView) {
            timer?.invalidate()
            timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self, weak view] _ in
                guard let view else { return }
                view.configuration.websiteDataStore.httpCookieStore.getAllCookies { cookies in
                    self?.onCookies(cookies)
                }
            }
        }

        func stop() {
            timer?.invalidate()
            timer = nil
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { [weak self] cookies in
                self?.onCookies(cookies)
            }
        }
    }
}

enum PlatformLoginPage {
    static func url(for platform: LivePlatform) -> URL {
        switch platform {
        case .bilibili:
            return URL(string: "https://passport.bilibili.com/login")!
        case .douyu:
            return URL(string: "https://www.douyu.com/")!
        case .huya:
            return URL(string: "https://www.huya.com/")!
        case .douyin:
            return URL(string: "https://www.douyin.com/")!
        }
    }

    static func cookieHeader(platform: LivePlatform, cookies: [HTTPCookie]) -> String {
        let allowed: [String]
        switch platform {
        case .bilibili: allowed = ["bilibili.com"]
        case .douyu: allowed = ["douyu.com"]
        case .huya: allowed = ["huya.com"]
        case .douyin: allowed = ["douyin.com"]
        }
        var jar: [String: String] = [:]
        for cookie in cookies {
            let domain = cookie.domain.lowercased()
            guard allowed.contains(where: { domain == $0 || domain.hasSuffix(".\($0)") || domain.hasSuffix($0) }) else { continue }
            jar[cookie.name] = cookie.value
        }
        return CookieSupport.header(from: jar)
    }
}

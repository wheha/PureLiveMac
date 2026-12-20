import AppKit
import SwiftUI

struct AccountSettingsView: View {
    @EnvironmentObject private var accounts: AccountStore
    @State private var loginPlatform: LivePlatform?
    @State private var showWebLogin = false
    @State private var qrImage: NSImage?
    @State private var qrStatus = "正在生成二维码"
    @State private var qrTask: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("账号")
                .font(.title2.weight(.semibold))
                .padding(.horizontal, 24)
                .padding(.top, 22)
                .padding(.bottom, 6)
            Text("登录后可使用该账号可用的画质。未登录也可以继续观看。")
                .font(.callout)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 24)
                .padding(.bottom, 16)

            ForEach(LivePlatform.allCases) { platform in
                accountRow(platform)
                if platform != LivePlatform.allCases.last {
                    Divider().padding(.leading, 24)
                }
            }

            if loginPlatform == .bilibili, !accounts.isLoggedIn(.bilibili) {
                bilibiliQR
                    .padding(.top, 18)
            }

            Spacer(minLength: 0)
        }
        .frame(minWidth: 460, minHeight: 420)
        .sheet(isPresented: $showWebLogin) {
            if let loginPlatform {
                webLogin(loginPlatform)
            }
        }
        .onDisappear { qrTask?.cancel() }
    }

    private func accountRow(_ platform: LivePlatform) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(platform.title)
                Text(statusText(platform))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if accounts.isLoggedIn(platform) {
                Button("退出") {
                    accounts.logout(platform)
                    if loginPlatform == platform {
                        loginPlatform = nil
                        qrTask?.cancel()
                    }
                }
            } else {
                Button("登录") {
                    startLogin(platform)
                }
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 12)
    }

    private func statusText(_ platform: LivePlatform) -> String {
        if let account = accounts.account(for: platform), account.isLoggedIn {
            return account.displayName
        }
        return "未登录"
    }

    private var bilibiliQR: some View {
        VStack(spacing: 10) {
            if let qrImage {
                Image(nsImage: qrImage)
                    .interpolation(.none)
                    .resizable()
                    .frame(width: 168, height: 168)
            } else {
                ProgressView()
                    .frame(width: 168, height: 168)
            }
            Text(qrStatus)
                .foregroundStyle(.secondary)
            HStack {
                Button("刷新二维码") { startQR() }
                Button("改用网页登录") { showWebLogin = true }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.bottom, 20)
    }

    private func webLogin(_ platform: LivePlatform) -> some View {
        VStack(spacing: 0) {
            HStack {
                Text("登录\(platform.title)")
                    .font(.headline)
                Spacer()
                Button("完成") { showWebLogin = false }
            }
            .padding(12)
            LoginWebView(url: PlatformLoginPage.url(for: platform)) { cookies in
                let header = PlatformLoginPage.cookieHeader(platform: platform, cookies: cookies)
                if CookieSupport.looksLoggedIn(platform, cookie: header) {
                    accounts.save(platform: platform, cookie: header)
                    showWebLogin = false
                    loginPlatform = nil
                }
            }
        }
        .frame(minWidth: 880, minHeight: 640)
    }

    private func startLogin(_ platform: LivePlatform) {
        loginPlatform = platform
        if platform == .bilibili {
            startQR()
        } else {
            showWebLogin = true
        }
    }

    private func startQR() {
        qrTask?.cancel()
        qrImage = nil
        qrStatus = "正在生成二维码"
        qrTask = Task {
            do {
                let ticket = try await BilibiliQRLogin.generate()
                await MainActor.run {
                    qrImage = ticket.image
                    qrStatus = "请使用哔哩哔哩 App 扫码"
                }
                while !Task.isCancelled {
                    try await Task.sleep(nanoseconds: 1_500_000_000)
                    let state = try await BilibiliQRLogin.poll(key: ticket.key)
                    switch state {
                    case .waiting:
                        await MainActor.run { qrStatus = "等待扫码" }
                    case .scanned:
                        await MainActor.run { qrStatus = "已扫码，请在手机上确认" }
                    case .expired:
                        await MainActor.run { qrStatus = "二维码已失效，请刷新" }
                        return
                    case .success(let cookie):
                        await MainActor.run {
                            accounts.save(platform: .bilibili, cookie: cookie)
                            qrStatus = "登录成功"
                            loginPlatform = nil
                        }
                        return
                    case .failed(let message):
                        await MainActor.run { qrStatus = CookieSupport.redacted(message) }
                        return
                    }
                }
            } catch {
                await MainActor.run { qrStatus = CookieSupport.redacted(error.localizedDescription) }
            }
        }
    }
}

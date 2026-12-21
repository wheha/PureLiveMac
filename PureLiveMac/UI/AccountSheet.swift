import SwiftUI

struct AccountSheet: View {
    @EnvironmentObject private var accounts: AccountStore
    @Environment(\.dismiss) private var dismiss
    @State private var platform: LivePlatform = .bilibili
    @State private var showWebLogin = false
    @State private var qrImage: NSImage?
    @State private var qrStatus = "正在生成二维码"
    @State private var qrTask: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("平台账号").font(.title2.weight(.semibold))
                Spacer()
                Button("关闭") { dismiss() }
            }
            Text("登录后取流会带上该平台会话，并选择这个账号实际能拿到的最高画质。未登录仍可按原来的可用画质播放。")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Picker("平台", selection: $platform) {
                ForEach(LivePlatform.allCases) { item in
                    Text(item.title).tag(item)
                }
            }
            .pickerStyle(.segmented)

            accountStatus

            if platform == .bilibili, !accounts.isLoggedIn(.bilibili) {
                bilibiliQR
            }

            HStack {
                if accounts.isLoggedIn(platform) {
                    Button("退出登录") {
                        accounts.logout(platform)
                    }
                } else {
                    Button(platform == .bilibili ? "改用网页登录" : "打开登录页") {
                        showWebLogin = true
                    }
                    if platform == .bilibili {
                        Button("刷新二维码") { startQR() }
                    }
                }
                Spacer()
            }
            Spacer()
        }
        .padding(20)
        .frame(minWidth: 560, minHeight: 520)
        .background(Color.white)
        .preferredColorScheme(.light)
        .sheet(isPresented: $showWebLogin) {
            webLogin
        }
        .onAppear { if platform == .bilibili { startQR() } }
        .onChange(of: platform) { _, newValue in
            qrTask?.cancel()
            if newValue == .bilibili, !accounts.isLoggedIn(.bilibili) { startQR() }
        }
        .onDisappear { qrTask?.cancel() }
    }

    private var accountStatus: some View {
        HStack {
            if let account = accounts.account(for: platform), account.isLoggedIn {
                Label("已登录 \(account.displayName)", systemImage: "person.crop.circle.fill")
            } else {
                Label("未登录", systemImage: "person.crop.circle")
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
    }

    private var bilibiliQR: some View {
        VStack(spacing: 10) {
            if let qrImage {
                Image(nsImage: qrImage)
                    .interpolation(.none)
                    .resizable()
                    .frame(width: 196, height: 196)
            } else {
                ProgressView().frame(width: 196, height: 196)
            }
            Text(qrStatus).foregroundStyle(.secondary)
            Text("使用哔哩哔哩 App 扫码并确认。不会在应用内收集账号密码。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }

    private var webLogin: some View {
        VStack(spacing: 0) {
            HStack {
                Text("登录\(platform.title)").font(.headline)
                Spacer()
                Button("完成") { showWebLogin = false }
            }
            .padding(12)
            LoginWebView(url: PlatformLoginPage.url(for: platform)) { cookies in
                let header = PlatformLoginPage.cookieHeader(platform: platform, cookies: cookies)
                if CookieSupport.looksLoggedIn(platform, cookie: header) {
                    accounts.save(platform: platform, cookie: header)
                    showWebLogin = false
                }
            }
        }
        .frame(minWidth: 880, minHeight: 640)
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

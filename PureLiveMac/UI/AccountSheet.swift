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
        VStack(spacing: 0) {
            HStack {
                Text("平台账号")
                    .font(.title3.weight(.semibold))
                Spacer()
                Button("完成") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 20)
            .padding(.top, 18)
            .padding(.bottom, 10)

            Form {
                Section {
                    Picker("平台", selection: $platform) {
                        ForEach(LivePlatform.allCases) { item in
                            Text(item.title).tag(item)
                        }
                    }
                    .pickerStyle(.segmented)

                    Text("登录后取流会携带该平台会话 Cookie（以仅当前用户可读的私有权限本地保存），自动解锁并选用账号最高可用画质。未登录仍可正常观看可用画质。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Section("当前状态") {
                    HStack(spacing: 10) {
                        Text(platform.badgeLetter)
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 28, height: 28)
                            .background(platform.badgeColor)
                            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))

                        if let account = accounts.account(for: platform), account.isLoggedIn {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("已登录")
                                    .font(.system(size: 13, weight: .semibold))
                                Text(account.displayName)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(.green)
                        } else {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("未登录")
                                    .font(.system(size: 13, weight: .medium))
                                Text("使用游客可用画质")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                        }
                    }
                    .padding(.vertical, 2)

                    if platform == .bilibili, !accounts.isLoggedIn(.bilibili) {
                        bilibiliQR
                    }

                    HStack(spacing: 10) {
                        if accounts.isLoggedIn(platform) {
                            Button("退出登录", role: .destructive) {
                                accounts.logout(platform)
                            }
                        } else {
                            Button(platform == .bilibili ? "改用网页登录" : "打开网页登录") {
                                showWebLogin = true
                            }
                            if platform == .bilibili {
                                Button("刷新二维码") { startQR() }
                            }
                        }
                        Spacer()
                    }
                    .padding(.top, 2)
                }
            }
            .formStyle(.grouped)
        }
        .frame(width: 520, height: platform == .bilibili && !accounts.isLoggedIn(.bilibili) ? 560 : 340)
        .animation(.snappy(duration: 0.22), value: platform)
        .sheet(isPresented: $showWebLogin) {
            webLogin
        }
        .onAppear {
            if platform == .bilibili, !accounts.isLoggedIn(.bilibili) {
                startQR()
            }
        }
        .onChange(of: platform) { _, newValue in
            qrTask?.cancel()
            if newValue == .bilibili, !accounts.isLoggedIn(.bilibili) {
                startQR()
            }
        }
        .onDisappear { qrTask?.cancel() }
    }

    private var bilibiliQR: some View {
        VStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.white)
                    .frame(width: 204, height: 204)
                    .shadow(color: .black.opacity(0.08), radius: 6, y: 2)
                if let qrImage {
                    Image(nsImage: qrImage)
                        .interpolation(.none)
                        .resizable()
                        .frame(width: 184, height: 184)
                } else {
                    ProgressView()
                }
            }
            Text(qrStatus)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(.primary)
            Text("请使用哔哩哔哩 App 扫码确认，应用不会收集账号密码。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
    }

    private var webLogin: some View {
        VStack(spacing: 0) {
            HStack {
                Text("登录\(platform.title)")
                    .font(.headline)
                Spacer()
                Button("完成") { showWebLogin = false }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            Divider()
            LoginWebView(url: PlatformLoginPage.url(for: platform)) { cookies in
                let header = PlatformLoginPage.cookieHeader(platform: platform, cookies: cookies)
                if CookieSupport.looksLoggedIn(platform, cookie: header) {
                    accounts.save(platform: platform, cookie: header)
                    showWebLogin = false
                }
            }
        }
        .frame(minWidth: 860, minHeight: 620)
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

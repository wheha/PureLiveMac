import SwiftUI

struct SettingsPanel: View {
    @EnvironmentObject private var accounts: AccountStore
    let onClose: () -> Void
    let onLogin: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("设置")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(ChromeTheme.text)
                Spacer()
                Button("完成", action: onClose)
                    .buttonStyle(.plain)
                    .foregroundStyle(ChromeTheme.accent)
            }

            VStack(alignment: .leading, spacing: 10) {
                Text("账号")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(ChromeTheme.text)
                Text("登录放在设置里。登录后会按该账号实际能拿到的最高画质取流。未登录也可以看推荐和直播。")
                    .font(.system(size: 12))
                    .foregroundStyle(ChromeTheme.muted)
                    .fixedSize(horizontal: false, vertical: true)

                ForEach(LivePlatform.allCases) { platform in
                    HStack {
                        Text(platform.title)
                            .foregroundStyle(ChromeTheme.text)
                        Spacer()
                        Text(accounts.isLoggedIn(platform) ? "已登录" : "未登录")
                            .foregroundStyle(ChromeTheme.faint)
                    }
                    .font(.system(size: 12))
                    .padding(.vertical, 4)
                }

                Button("管理登录", action: onLogin)
                    .buttonStyle(.plain)
                    .foregroundStyle(ChromeTheme.accent)
                    .font(.system(size: 12, weight: .medium))
            }
            .padding(14)
            .background(Color.white.opacity(0.04))
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

            Spacer()
        }
        .padding(20)
        .frame(width: 360, height: 360)
        .background(ChromeTheme.sidebar)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(ChromeTheme.line, lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.35), radius: 24, y: 10)
    }
}

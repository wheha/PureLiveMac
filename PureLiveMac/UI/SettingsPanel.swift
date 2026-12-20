import SwiftUI

struct SettingsPanel: View {
    let onClose: () -> Void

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
                Text("登录放在设置里。当前还没有登录，未登录也可以看推荐和直播。")
                    .font(.system(size: 12))
                    .foregroundStyle(ChromeTheme.muted)
                    .fixedSize(horizontal: false, vertical: true)

                ForEach(LivePlatform.allCases) { platform in
                    HStack {
                        Text(platform.title)
                            .foregroundStyle(ChromeTheme.text)
                        Spacer()
                        Text("未登录")
                            .foregroundStyle(ChromeTheme.faint)
                        Button("登录") {}
                            .buttonStyle(.plain)
                            .foregroundStyle(ChromeTheme.accent)
                            .disabled(true)
                            .help("登录会在后续接入")
                    }
                    .font(.system(size: 12))
                    .padding(.vertical, 4)
                }
            }
            .padding(14)
            .background(Color.white.opacity(0.04))
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

            Spacer()
        }
        .padding(20)
        .frame(width: 360, height: 340)
        .background(ChromeTheme.sidebar)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(ChromeTheme.line, lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.35), radius: 24, y: 10)
    }
}

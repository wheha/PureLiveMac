import SwiftUI

struct ShortcutsSheet: View {
    @Environment(\.dismiss) private var dismiss

    private struct ShortcutItem: Identifiable {
        let id = UUID()
        let title: String
        let keys: [String]
    }

    private let navigationItems: [ShortcutItem] = [
        ShortcutItem(title: "切换平台（哔哩哔哩 / 虎牙 / 斗鱼 / 抖音）", keys: ["⌘1–4"]),
        ShortcutItem(title: "打开关注（兼容 ⌘5）", keys: ["⌥⌘B"]),
        ShortcutItem(title: "打开观看历史（兼容 ⌘6）", keys: ["⌘Y"]),
        ShortcutItem(title: "聚焦搜索直播间", keys: ["⌘F"]),
        ShortcutItem(title: "刷新列表 / 重连当前线路", keys: ["⌘R"]),
        ShortcutItem(title: "返回浏览页（保留直播标签）", keys: ["⌘["]),
        ShortcutItem(title: "切换上一个 / 下一个已打开直播间", keys: ["⇧⌘[ / ]", "⌃Tab"]),
        ShortcutItem(title: "关闭当前直播间标签", keys: ["⌘W"]),
        ShortcutItem(title: "显示 / 隐藏侧边栏", keys: ["⌘B"]),
        ShortcutItem(title: "窗口置顶（非全屏）", keys: ["⌃⌘T", "T"]),
        ShortcutItem(title: "平台账号管理", keys: ["⇧⌘A"]),
        ShortcutItem(title: "设置 / 快捷键一览", keys: ["⌘,", "⌘/"]),
    ]

    private let browseItems: [ShortcutItem] = [
        ShortcutItem(title: "聚焦搜索框", keys: ["/"]),
        ShortcutItem(title: "切换上一个 / 下一个主分类", keys: ["[ / ]", "⌥← / →"]),
        ShortcutItem(title: "清空并退出搜索", keys: ["Esc"]),
    ]

    private let playerItems: [ShortcutItem] = [
        ShortcutItem(title: "播放 / 暂停（支持键盘媒体键）", keys: ["Space", "⏯"]),
        ShortcutItem(title: "静音 / 取消静音", keys: ["M"]),
        ShortcutItem(title: "音量 ±10%（微调 ±2%）", keys: ["↑ / ↓", "⇧↑ / ↓"]),
        ShortcutItem(title: "回到直播前沿 (LIVE)", keys: ["L"]),
        ShortcutItem(title: "循环切换画质", keys: ["Q"]),
        ShortcutItem(title: "切换下一条线路", keys: ["N"]),
        ShortcutItem(title: "适应窗口 / 铺满画面", keys: ["A"]),
        ShortcutItem(title: "关注 / 取消关注当前主播", keys: ["⌘D", "S"]),
        ShortcutItem(title: "画中画切换", keys: ["P", "⌃⌘P"]),
        ShortcutItem(title: "纯视频全屏切换", keys: ["F", "⌃⌘F"]),
        ShortcutItem(title: "显示 / 隐藏诊断信息", keys: ["I", "⌘I"]),
        ShortcutItem(title: "刷新重连当前线路", keys: ["R", "⌘R"]),
        ShortcutItem(title: "退出全屏 / 返回浏览页", keys: ["Esc"]),
    ]

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("快捷键一览")
                    .font(.title3.weight(.semibold))
                Spacer()
                Button("完成") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)
            .padding(.bottom, 10)

            Form {
                Section("导航与窗口") {
                    ForEach(navigationItems) { item in
                        shortcutRow(item)
                    }
                }

                Section("浏览选台") {
                    ForEach(browseItems) { item in
                        shortcutRow(item)
                    }
                }

                Section("直播播放（非输入态生效）") {
                    ForEach(playerItems) { item in
                        shortcutRow(item)
                    }
                }

                Section {
                    Text("所有带修饰键的菜单命令均可在「系统设置 → 键盘 → 键盘快捷键 → App 快捷键」中按个人习惯自定义；⌘H 保留给 macOS 隐藏应用。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .formStyle(.grouped)
        }
        .frame(width: 540, height: 610)
        .onExitCommand { dismiss() }
    }

    private func shortcutRow(_ item: ShortcutItem) -> some View {
        HStack(spacing: 12) {
            Text(item.title)
                .font(.system(size: 13))
            Spacer(minLength: 12)
            HStack(spacing: 6) {
                ForEach(item.keys, id: \.self) { key in
                    Text(key)
                        .font(.system(size: 11, weight: .medium, design: .rounded).monospacedDigit())
                        .foregroundStyle(AppleTheme.label)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .fill(Color.primary.opacity(0.065))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .strokeBorder(AppleTheme.hairline, lineWidth: 0.6)
                        )
                }
            }
        }
        .padding(.vertical, 1)
    }
}

import SwiftUI

struct PlatformColumn: View {
    @Binding var selection: SidebarItem
    @Binding var expandedPlatforms: Set<LivePlatform>
    let rail: RailItem
    let categories: [LivePlatform: [LiveCategory]]
    let onBrowse: () -> Void

    private let platforms: [LivePlatform] = [.bilibili, .huya, .douyu, .douyin]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(headerTitle)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(ChromeTheme.faint)
                .padding(.horizontal, 14)
                .padding(.top, 14)
                .padding(.bottom, 8)

            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(platforms) { platform in
                        platformBlock(platform)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 12)
            }
        }
        .frame(width: 196)
        .background(ChromeTheme.sidebar)
        .overlay(alignment: .trailing) {
            Rectangle().fill(ChromeTheme.line).frame(width: 1)
        }
    }

    private var headerTitle: String {
        switch rail {
        case .explore: return "平台"
        case .favorites: return "关注"
        case .history: return "历史"
        }
    }

    private func platformBlock(_ platform: LivePlatform) -> some View {
        let expanded = expandedPlatforms.contains(platform)
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Button {
                    if expanded {
                        expandedPlatforms.remove(platform)
                    } else {
                        expandedPlatforms.insert(platform)
                    }
                } label: {
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(ChromeTheme.faint)
                        .frame(width: 16, height: 22)
                }
                .buttonStyle(.plain)
                .help(expanded ? "收起分类" : "展开分类")

                Button {
                    selection = .recommend(platform)
                    onBrowse()
                    expandedPlatforms.insert(platform)
                } label: {
                    Text(platform.title)
                        .font(.system(size: 12, weight: isPlatformSelected(platform) ? .semibold : .regular))
                        .foregroundStyle(isPlatformSelected(platform) ? ChromeTheme.text : ChromeTheme.muted)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .background(isPlatformSelected(platform) && !isAreaSelected(platform) ? ChromeTheme.selectedRow : Color.clear)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))

            if expanded {
                categoryList(platform)
            }
        }
    }

    @ViewBuilder
    private func categoryList(_ platform: LivePlatform) -> some View {
        let items = categories[platform] ?? []
        if items.isEmpty {
            Text("正在读取分类")
                .font(.system(size: 11))
                .foregroundStyle(ChromeTheme.faint)
                .padding(.leading, 28)
                .padding(.vertical, 4)
        } else {
            ForEach(items) { category in
                DisclosureGroup {
                    ForEach(category.children) { area in
                        Button {
                            selection = .area(area)
                            onBrowse()
                        } label: {
                            Text(area.areaName)
                                .font(.system(size: 11, weight: selection == .area(area) ? .semibold : .regular))
                                .foregroundStyle(selection == .area(area) ? ChromeTheme.text : ChromeTheme.muted)
                                .lineLimit(1)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(selection == .area(area) ? ChromeTheme.selectedRow : Color.clear)
                                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                } label: {
                    Text(category.name)
                        .font(.system(size: 11))
                        .foregroundStyle(ChromeTheme.muted)
                }
                .padding(.leading, 22)
                .padding(.trailing, 4)
            }
        }
    }

    private func isPlatformSelected(_ platform: LivePlatform) -> Bool {
        switch selection {
        case .recommend(let current): return current == platform
        case .area(let area): return area.platform == platform
        default: return false
        }
    }

    private func isAreaSelected(_ platform: LivePlatform) -> Bool {
        if case .area(let area) = selection { return area.platform == platform }
        return false
    }
}

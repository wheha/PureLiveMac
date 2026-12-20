import SwiftUI

struct SidebarPanel: View {
    let rail: RailItem
    @Binding var selection: SidebarItem
    @Binding var expandedPlatforms: Set<LivePlatform>
    @Binding var searchText: String
    @Binding var platformColumnCollapsed: Bool
    let categories: [LivePlatform: [LiveCategory]]
    let onSelectRail: (RailItem) -> Void
    let onBrowse: () -> Void
    let onSearch: () -> Void
    let onSettings: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 0) {
                VStack(spacing: 0) {
                    Color.clear.frame(height: 32)
                    if platformColumnCollapsed {
                        Button {
                            platformColumnCollapsed = false
                        } label: {
                            Image(systemName: "sidebar.right")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(ChromeTheme.muted)
                                .frame(width: 36, height: 22)
                        }
                        .buttonStyle(.plain)
                        .help("展开平台列")
                        .padding(.bottom, 4)
                    }
                    IconRail(selection: rail, onSelect: onSelectRail)
                }

                if !platformColumnCollapsed {
                    Rectangle()
                        .fill(ChromeTheme.line)
                        .frame(width: 1)

                    VStack(alignment: .leading, spacing: 0) {
                        Color.clear.frame(height: 32)
                        HStack(spacing: 6) {
                            searchField
                            collapseButton
                        }
                        .padding(.horizontal, 8)
                        .padding(.bottom, 8)
                        PlatformColumn(
                            selection: $selection,
                            expandedPlatforms: $expandedPlatforms,
                            categories: categories,
                            onBrowse: onBrowse
                        )
                    }
                }
            }

            Button(action: onSettings) {
                HStack(spacing: 6) {
                    Image(systemName: "gearshape")
                    if !platformColumnCollapsed {
                        Text("设置")
                    }
                }
                .font(.system(size: 11))
                .foregroundStyle(ChromeTheme.muted)
                .frame(maxWidth: .infinity, alignment: platformColumnCollapsed ? .center : .leading)
                .padding(.horizontal, platformColumnCollapsed ? 0 : 12)
                .padding(.vertical, 8)
            }
            .buttonStyle(.plain)
            .help("设置")
        }
        .frame(width: platformColumnCollapsed ? 76 : 248)
        .background(ChromeTheme.sidebar)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var collapseButton: some View {
        Button {
            platformColumnCollapsed = true
        } label: {
            Image(systemName: "sidebar.left")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(ChromeTheme.muted)
                .frame(width: 22, height: 26)
        }
        .buttonStyle(.plain)
        .help("收起平台列")
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11))
                .foregroundStyle(ChromeTheme.faint)
            TextField("搜索", text: $searchText)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .foregroundStyle(ChromeTheme.text)
                .onSubmit(onSearch)
        }
        .padding(.horizontal, 8)
        .frame(height: 26)
        .background(ChromeTheme.field)
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
    }
}

import SwiftUI

struct SidebarPanel: View {
    let rail: RailItem
    @Binding var selection: SidebarItem
    @Binding var expandedPlatforms: Set<LivePlatform>
    @Binding var searchText: String
    let categories: [LivePlatform: [LiveCategory]]
    let onSelectRail: (RailItem) -> Void
    let onBrowse: () -> Void
    let onSearch: () -> Void
    let onAccount: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Color.clear.frame(height: 36)

            searchField
                .padding(.horizontal, 10)
                .padding(.bottom, 10)

            HStack(spacing: 0) {
                IconRail(selection: rail, onSelect: onSelectRail)

                Rectangle()
                    .fill(ChromeTheme.line)
                    .frame(width: 1)

                PlatformColumn(
                    selection: $selection,
                    expandedPlatforms: $expandedPlatforms,
                    rail: rail,
                    categories: categories,
                    onBrowse: onBrowse
                )
            }

            Button(action: onAccount) {
                HStack(spacing: 6) {
                    Image(systemName: "person.crop.circle")
                    Text("账号")
                }
                .font(.system(size: 11))
                .foregroundStyle(ChromeTheme.muted)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
            }
            .buttonStyle(.plain)
        }
        .frame(width: 268)
        .background(ChromeTheme.sidebar)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11))
                .foregroundStyle(ChromeTheme.faint)
            TextField("搜索房间或主播", text: $searchText)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .foregroundStyle(ChromeTheme.text)
                .onSubmit(onSearch)
        }
        .padding(.horizontal, 8)
        .frame(height: 28)
        .background(ChromeTheme.field)
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
    }
}

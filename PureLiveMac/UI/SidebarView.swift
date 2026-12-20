import SwiftUI

struct SidebarView: View {
    @Binding var selection: SidebarItem
    let favoritesCount: Int
    let historyCount: Int
    let openedRooms: [LiveRoom]
    let selectedRoomID: String?
    let categories: [LiveCategory]
    let platform: LivePlatform
    let onOpenRoom: (LiveRoom) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    section("资料库") {
                        row("关注", count: favoritesCount, selected: selection == .favorites && selectedRoomID == nil) {
                            selection = .favorites
                        }
                        row("最近看过", count: historyCount, selected: selection == .history && selectedRoomID == nil) {
                            selection = .history
                        }
                    }

                    section("已打开") {
                        if openedRooms.isEmpty {
                            Text("还没有打开的房间")
                                .font(.system(size: 11))
                                .foregroundStyle(ChromeTheme.faint)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                        } else {
                            ForEach(openedRooms) { room in
                                openedRow(room)
                            }
                        }
                    }

                    section("平台") {
                        ForEach(LivePlatform.allCases) { item in
                            row(item.title, selected: isPlatformSelected(item) && selectedRoomID == nil) {
                                selection = .recommend(item)
                            }
                        }
                    }

                    section(platform.title) {
                        row("推荐", selected: selection == .recommend(platform) && selectedRoomID == nil) {
                            selection = .recommend(platform)
                        }
                        ForEach(categories) { category in
                            DisclosureGroup {
                                ForEach(category.children) { area in
                                    row(area.areaName, selected: selection == .area(area) && selectedRoomID == nil) {
                                        selection = .area(area)
                                    }
                                    .padding(.leading, 8)
                                }
                            } label: {
                                Text(category.name)
                                    .font(.system(size: 12))
                                    .foregroundStyle(ChromeTheme.muted)
                            }
                            .padding(.horizontal, 8)
                        }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.top, 14)
                .padding(.bottom, 12)
            }

            Text("\(openedRooms.count) 个房间开着")
                .font(.system(size: 11))
                .foregroundStyle(ChromeTheme.faint)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
        }
        .frame(width: 196)
        .background(ChromeTheme.sidebar)
        .overlay(alignment: .trailing) {
            Rectangle().fill(ChromeTheme.line).frame(width: 1)
        }
    }

    private func isPlatformSelected(_ item: LivePlatform) -> Bool {
        switch selection {
        case .recommend(let platform): return platform == item
        case .area(let area): return area.platform == item
        default: return false
        }
    }

    private func section(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(ChromeTheme.faint)
                .padding(.horizontal, 8)
                .padding(.bottom, 2)
            content()
        }
    }

    private func row(_ title: String, count: Int? = nil, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(title)
                    .font(.system(size: 12, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? ChromeTheme.text : ChromeTheme.muted)
                    .lineLimit(1)
                Spacer()
                if let count, count > 0 {
                    Text("\(count)")
                        .font(.system(size: 11))
                        .foregroundStyle(ChromeTheme.faint)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(selected ? ChromeTheme.selectedRow : Color.clear)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private func openedRow(_ room: LiveRoom) -> some View {
        let selected = selectedRoomID == room.id
        return Button {
            onOpenRoom(room)
        } label: {
            HStack(spacing: 6) {
                Circle()
                    .fill(room.isLive ? ChromeTheme.live : ChromeTheme.faint)
                    .frame(width: 6, height: 6)
                Text(room.tabTitle)
                    .font(.system(size: 12, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? ChromeTheme.text : ChromeTheme.muted)
                    .lineLimit(1)
                Spacer()
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(selected ? ChromeTheme.selectedRow : Color.clear)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

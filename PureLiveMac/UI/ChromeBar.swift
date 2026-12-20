import SwiftUI

struct ChromeBar: View {
    let tabs: [LiveRoom]
    let sleepingIDs: Set<String>
    let selectedRoomID: String?
    let statusText: String
    let statusLive: Bool
    @Binding var searchText: String
    let onSelectRecommend: () -> Void
    let onSelectRoom: (LiveRoom) -> Void
    let onCloseRoom: (LiveRoom) -> Void
    let onPlus: () -> Void
    let onSearch: () -> Void
    let onAccount: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Color.clear.frame(width: 70, height: 1)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    recommendTab
                    ForEach(tabs) { room in
                        roomTab(room)
                    }
                    plusButton
                }
            }
            .frame(maxWidth: .infinity, maxHeight: 42, alignment: .leading)

            Spacer(minLength: 8)

            statusLabel
            searchField
            accountButton
        }
        .padding(.trailing, 12)
        .frame(height: 42)
        .background(ChromeTheme.chrome)
        .background(WindowDragRegion())
        .overlay(alignment: .bottom) {
            Rectangle().fill(ChromeTheme.line).frame(height: 1)
        }
    }

    private var recommendTab: some View {
        let active = selectedRoomID == nil
        return Button(action: onSelectRecommend) {
            Text("推荐")
                .font(.system(size: 12, weight: active ? .semibold : .regular))
                .foregroundStyle(active ? ChromeTheme.text : ChromeTheme.muted)
                .padding(.horizontal, 12)
                .frame(height: 28)
                .background(active ? ChromeTheme.tabActive : Color.clear)
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay(alignment: .bottom) {
                    if active {
                        Capsule()
                            .fill(ChromeTheme.accent)
                            .frame(height: 2)
                            .padding(.horizontal, 10)
                            .offset(y: 5)
                    }
                }
        }
        .buttonStyle(.plain)
        .help("回到封面墙")
    }

    private func roomTab(_ room: LiveRoom) -> some View {
        let active = selectedRoomID == room.id
        return HStack(spacing: 6) {
            Button {
                onSelectRoom(room)
            } label: {
                HStack(spacing: 4) {
                    Text(room.tabTitle)
                        .font(.system(size: 12, weight: active ? .semibold : .regular))
                        .foregroundStyle(active ? ChromeTheme.text : ChromeTheme.muted)
                        .lineLimit(1)
                    if sleepingIDs.contains(room.id) {
                        Text("休眠")
                            .font(.system(size: 9, weight: .medium))
                            .foregroundStyle(ChromeTheme.faint)
                    }
                }
                .frame(maxWidth: 140, alignment: .leading)
            }
            .buttonStyle(.plain)

            Button {
                onCloseRoom(room)
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(ChromeTheme.muted)
                    .frame(width: 14, height: 14)
            }
            .buttonStyle(.plain)
            .help("关闭")
        }
        .padding(.leading, 10)
        .padding(.trailing, 6)
        .frame(height: 28)
        .background(active ? ChromeTheme.tabActive : Color.clear)
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay(alignment: .bottom) {
            if active {
                Capsule()
                    .fill(ChromeTheme.accent)
                    .frame(height: 2)
                    .padding(.horizontal, 10)
                    .offset(y: 5)
            }
        }
    }

    private var plusButton: some View {
        Button(action: onPlus) {
            Image(systemName: "plus")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(ChromeTheme.muted)
                .frame(width: 24, height: 24)
                .background(Color.white.opacity(0.06))
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .help("找房间")
    }

    private var statusLabel: some View {
        HStack(spacing: 6) {
            if statusLive {
                Circle()
                    .fill(ChromeTheme.live)
                    .frame(width: 6, height: 6)
            }
            Text(statusText)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(statusLive ? ChromeTheme.live : ChromeTheme.muted)
                .lineLimit(1)
        }
        .frame(maxWidth: 180, alignment: .trailing)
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
        .frame(width: 168, height: 26)
        .background(ChromeTheme.field)
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
    }

    private var accountButton: some View {
        Button(action: onAccount) {
            Image(systemName: "person.crop.circle")
                .font(.system(size: 16))
                .foregroundStyle(ChromeTheme.muted)
                .frame(width: 26, height: 26)
        }
        .buttonStyle(.plain)
        .help("账号")
    }
}

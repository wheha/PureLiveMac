import SwiftUI

struct ChromeBar: View {
    let tabs: [LiveRoom]
    let sleepingIDs: Set<String>
    let selectedRoomID: String?
    let onSelectRecommend: () -> Void
    let onSelectRoom: (LiveRoom) -> Void
    let onCloseRoom: (LiveRoom) -> Void
    let onPlus: () -> Void

    var body: some View {
        HStack(spacing: 8) {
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
        }
        .padding(.horizontal, 10)
        .frame(height: 42)
        .background(ChromeTheme.content)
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
}

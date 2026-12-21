import SwiftUI

struct RoomCard: View {
    let room: LiveRoom
    let favorite: Bool
    let onOpen: () -> Void
    let onFavorite: () -> Void

    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button(action: onOpen) {
                cover
            }
            .buttonStyle(.plain)

            HStack(alignment: .top, spacing: 8) {
                avatar
                VStack(alignment: .leading, spacing: 3) {
                    Text(room.title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(ChromeTheme.text)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, minHeight: 34, alignment: .topLeading)
                    Text(subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(ChromeTheme.muted)
                        .lineLimit(1)
                }
                Button(action: onFavorite) {
                    Image(systemName: favorite ? "star.fill" : "star")
                        .font(.system(size: 12))
                        .foregroundStyle(favorite ? ChromeTheme.accent : ChromeTheme.muted)
                }
                .buttonStyle(.plain)
                .opacity(favorite || hovering ? 1 : 0)
                .help(favorite ? "取消关注" : "关注")
            }
        }
        .onHover { hovering = $0 }
        .contextMenu {
            Button("打开") { onOpen() }
            Button(favorite ? "取消关注" : "关注") { onFavorite() }
        }
    }

    private var subtitle: String {
        if room.nick.isEmpty { return room.area }
        if room.area.isEmpty { return room.nick }
        return "\(room.nick) · \(room.area)"
    }

    private var cover: some View {
        Color.clear
            .aspectRatio(16 / 9, contentMode: .fit)
            .overlay {
                AsyncImage(url: URL(string: room.cover)) { phase in
                    switch phase {
                    case .success(let image):
                        image.resizable().scaledToFill()
                    default:
                        Rectangle().fill(Color.white.opacity(0.06))
                    }
                }
            }
            .overlay(alignment: .topLeading) {
                HStack {
                    if !room.statusTitle.isEmpty {
                        Text(room.statusTitle)
                            .font(.system(size: 10, weight: .semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(room.isLive ? ChromeTheme.live.opacity(0.92) : Color.black.opacity(0.55))
                            .foregroundStyle(.white)
                            .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                    }
                    Spacer()
                    if !room.watching.isEmpty {
                        Text(room.watching)
                            .font(.system(size: 10, weight: .medium))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(Color.black.opacity(0.55))
                            .foregroundStyle(.white)
                            .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                    }
                }
                .padding(8)
            }
            .clipped()
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .opacity(room.status == .offline ? 0.72 : 1)
    }

    @ViewBuilder
    private var avatar: some View {
        Group {
            if let url = URL(string: room.avatar), !room.avatar.isEmpty {
                AsyncImage(url: url) { phase in
                    if case .success(let image) = phase {
                        image.resizable().scaledToFill()
                    } else {
                        Circle().fill(Color.white.opacity(0.12))
                    }
                }
            } else {
                Circle().fill(Color.white.opacity(0.12))
            }
        }
        .frame(width: 22, height: 22)
        .clipShape(Circle())
    }
}

import SwiftUI

struct RoomCard: View {
    let room: LiveRoom
    let favorite: Bool
    let onOpen: () -> Void
    let onFavorite: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: onOpen) {
            VStack(alignment: .leading, spacing: 8) {
                cover
                HStack(alignment: .top, spacing: 8) {
                    avatar
                    VStack(alignment: .leading, spacing: 3) {
                        Text(room.title)
                            .font(.headline)
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                        Text(room.nick.isEmpty ? room.area : room.nick)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    favoriteButton
                }
            }
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .contextMenu {
            Button("打开") { onOpen() }
            Button(favorite ? "取消关注" : "关注") { onFavorite() }
        }
    }

    private var cover: some View {
        ZStack(alignment: .topLeading) {
            AsyncImage(url: URL(string: room.cover)) { phase in
                switch phase {
                case .success(let image):
                    image.resizable().scaledToFill()
                default:
                    Rectangle().fill(.quaternary)
                }
            }
            .aspectRatio(16 / 9, contentMode: .fit)
            .clipped()

            HStack {
                if !room.statusTitle.isEmpty {
                    Text(room.statusTitle)
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(room.isLive ? Color.red.opacity(0.88) : Color.black.opacity(0.55))
                        .foregroundStyle(.white)
                        .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                }
                Spacer()
                if !room.watching.isEmpty {
                    Text(room.watching)
                        .font(.caption2)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(Color.black.opacity(0.5))
                        .foregroundStyle(.white)
                        .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                }
            }
            .padding(8)
        }
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .opacity(room.status == .offline ? 0.72 : 1)
    }

    @ViewBuilder
    private var avatar: some View {
        if let url = URL(string: room.avatar), !room.avatar.isEmpty {
            AsyncImage(url: url) { phase in
                if case .success(let image) = phase {
                    image.resizable().scaledToFill()
                } else {
                    Circle().fill(.quaternary)
                }
            }
            .frame(width: 22, height: 22)
            .clipShape(Circle())
        }
    }

    private var favoriteButton: some View {
        Button(action: onFavorite) {
            Image(systemName: favorite ? "star.fill" : "star")
                .foregroundStyle(favorite ? Color.accentColor : .secondary)
        }
        .buttonStyle(.plain)
        .opacity(favorite || hovering ? 1 : 0)
        .help(favorite ? "取消关注" : "关注")
    }
}

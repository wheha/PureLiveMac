import SwiftUI

struct RoomCard: View {
    let room: LiveRoom
    let favorite: Bool
    var showPlatformBadge: Bool = false
    let onOpen: () -> Void
    let onFavorite: () -> Void

    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            ZStack {
                cover
                    .onTapGesture(perform: onOpen)

                VStack {
                    HStack(alignment: .top) {
                        statusBadge
                        Spacer(minLength: 8)
                        if hovering || favorite {
                            favoriteButton
                                .transition(.opacity.combined(with: .scale(scale: 0.85)))
                        }
                    }
                    Spacer(minLength: 0)
                    HStack {
                        if showPlatformBadge {
                            platformPill
                        }
                        Spacer(minLength: 8)
                        if room.isLive, !watchingLabel.isEmpty {
                            viewerBadge
                        }
                    }
                }
                .padding(8)
            }
            .clipShape(RoundedRectangle(cornerRadius: AppleTheme.cardCornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: AppleTheme.cardCornerRadius, style: .continuous)
                    .strokeBorder(AppleTheme.hairline, lineWidth: 0.5)
            )
            .shadow(
                color: Color.black.opacity(hovering ? 0.16 : 0.06),
                radius: hovering ? 12 : 4,
                x: 0,
                y: hovering ? 6 : 2
            )
            .contentShape(RoundedRectangle(cornerRadius: AppleTheme.cardCornerRadius, style: .continuous))
            .onTapGesture(perform: onOpen)

            HStack(alignment: .top, spacing: 9) {
                avatar
                VStack(alignment: .leading, spacing: 3) {
                    Text(room.title)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(AppleTheme.label)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .frame(minHeight: 34, alignment: .topLeading)

                    HStack(spacing: 5) {
                        Text(room.nick.isEmpty ? room.platform.title : room.nick)
                            .font(.system(size: 12))
                            .foregroundStyle(AppleTheme.secondaryLabel)
                            .lineLimit(1)
                        if !room.area.isEmpty {
                            Text("·")
                                .font(.system(size: 12))
                                .foregroundStyle(AppleTheme.tertiaryLabel)
                            Text(room.area)
                                .font(.system(size: 11.5))
                                .foregroundStyle(AppleTheme.tertiaryLabel)
                                .lineLimit(1)
                        }
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 2)
            .contentShape(Rectangle())
            .onTapGesture(perform: onOpen)
        }
        .scaleEffect(hovering ? 1.015 : 1.0)
        .animation(.snappy(duration: 0.2), value: hovering)
        .onHover { hovering = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }

    private var cover: some View {
        Color.clear
            .aspectRatio(16 / 9, contentMode: .fit)
            .overlay {
                CachedAsyncImage(urlString: room.cover, maxPixelSize: 520) {
                    Rectangle()
                        .fill(AppleTheme.chipFill)
                        .overlay {
                            Image(systemName: "play.tv")
                                .font(.system(size: 20, weight: .light))
                                .foregroundStyle(AppleTheme.tertiaryLabel)
                        }
                }
            }
            .clipped()
            .opacity(room.isLive ? 1 : 0.68)
    }

    private var avatar: some View {
        CachedAsyncImage(urlString: room.avatar, maxPixelSize: 96) {
            Circle()
                .fill(room.platform.badgeColor.opacity(0.18))
                .overlay {
                    Text(String(room.nick.prefix(1)).isEmpty ? room.platform.badgeLetter : String(room.nick.prefix(1)))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(room.platform.badgeColor)
                }
        }
        .frame(width: 30, height: 30)
        .clipShape(Circle())
        .overlay(Circle().strokeBorder(AppleTheme.hairline, lineWidth: 0.5))
    }

    private var statusBadge: some View {
        HStack(spacing: 4) {
            if room.isLive {
                Circle()
                    .fill(AppleTheme.liveRed)
                    .frame(width: 6, height: 6)
                Text("直播中")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.white)
            } else {
                Text("未开播")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.white.opacity(0.9))
            }
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 3.5)
        .background(Color.black.opacity(room.isLive ? 0.62 : 0.50))
        .clipShape(RoundedRectangle(cornerRadius: AppleTheme.badgeCornerRadius, style: .continuous))
    }

    private var viewerBadge: some View {
        HStack(spacing: 3) {
            Image(systemName: "person.2.fill")
                .font(.system(size: 9, weight: .semibold))
            Text(watchingLabel)
                .font(.system(size: 10.5, weight: .medium).monospacedDigit())
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 6.5)
        .padding(.vertical, 3)
        .background(Color.black.opacity(0.62))
        .clipShape(RoundedRectangle(cornerRadius: AppleTheme.badgeCornerRadius, style: .continuous))
    }

    private var platformPill: some View {
        Text(room.platform.shortTitle)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 6)
            .padding(.vertical, 2.5)
            .background(room.platform.badgeColor.opacity(0.92))
            .clipShape(RoundedRectangle(cornerRadius: AppleTheme.badgeCornerRadius, style: .continuous))
    }

    private var favoriteButton: some View {
        Button(action: onFavorite) {
            Image(systemName: favorite ? "heart.fill" : "heart")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(favorite ? AppleTheme.liveRed : .white)
                .frame(width: 26, height: 26)
                .background(Color.black.opacity(0.55))
                .clipShape(Circle())
        }
        .buttonStyle(.plain)
        .help(favorite ? "取消关注" : "关注")
    }

    private var watchingLabel: String {
        WatchingFormat.text(room.watching)
    }
}

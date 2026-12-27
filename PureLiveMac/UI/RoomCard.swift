import SwiftUI

struct RoomCard: View {
    let room: LiveRoom
    let favorite: Bool
    var showPlatformBadge: Bool = false
    var showLiveStatusBadge: Bool = false
    var isCheckingLiveStatus: Bool = false
    var isInteractive: Bool = true
    let onOpen: () -> Void
    let onFavorite: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack {
                cover

                VStack {
                    HStack(alignment: .top) {
                        if showLiveStatusBadge {
                            liveStatusBadge
                        }
                        Spacer(minLength: 8)
                    }
                    Spacer(minLength: 0)
                    HStack {
                        if showPlatformBadge {
                            Text(room.platform.shortTitle)
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2.5)
                                .background(room.platform.badgeColor.opacity(0.90))
                                .clipShape(RoundedRectangle(cornerRadius: AppleTheme.badgeCornerRadius, style: .continuous))
                        }
                        Spacer(minLength: 8)
                        if room.isLive, !watchingLabel.isEmpty {
                            Text(watchingLabel)
                                .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                                .foregroundStyle(.white)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2.5)
                                .background(Color.black.opacity(0.58))
                                .clipShape(RoundedRectangle(cornerRadius: AppleTheme.badgeCornerRadius, style: .continuous))
                        }
                    }
                }
                .padding(8)
            }
            .clipShape(RoundedRectangle(cornerRadius: AppleTheme.cardCornerRadius, style: .continuous))
            .overlay(
                RoomCardCoverHoverOverlay(
                    favorite: favorite,
                    isInteractive: isInteractive,
                    onFavorite: onFavorite
                )
            )
            .contentShape(RoundedRectangle(cornerRadius: AppleTheme.cardCornerRadius, style: .continuous))
            .onTapGesture(perform: onOpen)

            HStack(alignment: .top, spacing: 8) {
                avatar
                VStack(alignment: .leading, spacing: 2.5) {
                    Text(room.title)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(AppleTheme.label)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .frame(minHeight: 33, alignment: .topLeading)

                    HStack(spacing: 4) {
                        Text(room.nick.isEmpty ? room.platform.title : room.nick)
                            .font(.system(size: 11.5))
                            .foregroundStyle(AppleTheme.secondaryLabel)
                            .lineLimit(1)
                        if !room.area.isEmpty {
                            Text("·")
                                .font(.system(size: 11.5))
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
            .padding(.horizontal, 1)
            .contentShape(Rectangle())
            .onTapGesture(perform: onOpen)
        }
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
            .opacity(coverOpacity)
    }

    private var coverOpacity: Double {
        switch room.status {
        case .live: return 1.0
        case .unknown: return 0.90
        case .offline, .carousel: return 0.65
        }
    }

    private var liveStatusBadge: some View {
        let dotColor: Color
        let label: String
        let textColor: Color
        switch room.status {
        case .live:
            dotColor = AppleTheme.liveRed
            label = "直播中"
            textColor = .white.opacity(0.96)
        case .unknown:
            dotColor = Color.white.opacity(0.45)
            label = isCheckingLiveStatus ? "检测中" : "状态未知"
            textColor = .white.opacity(0.88)
        case .offline, .carousel:
            dotColor = Color.white.opacity(0.45)
            label = "未开播"
            textColor = .white.opacity(0.88)
        }
        return HStack(spacing: 4.5) {
            Circle()
                .fill(dotColor)
                .frame(width: 5.5, height: 5.5)
            Text(label)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(textColor)
        }
        .padding(.horizontal, 6.5)
        .padding(.vertical, 3)
        .background(Color.black.opacity(0.62))
        .clipShape(RoundedRectangle(cornerRadius: AppleTheme.badgeCornerRadius, style: .continuous))
    }

    private var avatar: some View {
        CachedAsyncImage(urlString: room.avatar, maxPixelSize: 96) {
            Circle()
                .fill(room.platform.badgeColor.opacity(0.16))
                .overlay {
                    Text(String(room.nick.prefix(1)).isEmpty ? room.platform.badgeLetter : String(room.nick.prefix(1)))
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(room.platform.badgeColor)
                }
        }
        .frame(width: 28, height: 28)
        .clipShape(Circle())
        .overlay(Circle().strokeBorder(AppleTheme.hairline, lineWidth: 0.5))
    }

    private var watchingLabel: String {
        WatchingFormat.text(room.watching)
    }
}

private struct RoomCardCoverHoverOverlay: View {
    let favorite: Bool
    let isInteractive: Bool
    let onFavorite: () -> Void

    @State private var hovering = false

    var body: some View {
        ZStack(alignment: .topTrailing) {
            RoundedRectangle(cornerRadius: AppleTheme.cardCornerRadius, style: .continuous)
                .strokeBorder(
                    hovering ? Color.primary.opacity(0.22) : AppleTheme.hairline,
                    lineWidth: hovering ? 1.0 : 0.5
                )
                .allowsHitTesting(false)

            Button(action: onFavorite) {
                Image(systemName: favorite ? "heart.fill" : "heart")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(favorite ? AppleTheme.liveRed : .white)
                    .frame(width: 24, height: 24)
                    .background(Color.black.opacity(0.54))
                    .clipShape(Circle())
            }
            .buttonStyle(.plain)
            .help(favorite ? "取消关注" : "关注")
            .padding(8)
            .opacity(hovering || favorite ? 1 : 0)
            .allowsHitTesting(hovering || favorite)
        }
        .contentShape(RoundedRectangle(cornerRadius: AppleTheme.cardCornerRadius, style: .continuous))
        .onHover { entered in
            guard isInteractive else {
                if hovering { hovering = false }
                return
            }
            if hovering != entered {
                hovering = entered
            }
        }
        .onChange(of: isInteractive) { _, active in
            if !active && hovering {
                hovering = false
            }
        }
    }
}

import SwiftUI

struct PlayerPage: View {
    let room: LiveRoom
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var accounts: AccountStore
    @Environment(\.dismiss) private var dismiss
    @StateObject private var session = PlaybackSession()
    @State private var detail: LiveRoom?
    @State private var qualities: [LiveQuality] = []
    @State private var selectedQuality: LiveQuality?
    @State private var loading = true
    @State private var errorText: String?
    @State private var lastResolution: PlayResolution?
    @State private var lastQuality: LiveQuality?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(detail?.title ?? room.title).font(.title3.weight(.semibold))
                    Text("\(detail?.nick ?? room.nick) · \(room.platform.title)")
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button(library.isFavorite(detail ?? room) ? "已关注" : "关注") {
                    library.toggleFavorite(detail ?? room)
                }
                Text(accounts.isLoggedIn(room.platform) ? "已登录，按账号最高画质" : "未登录，使用当前可用画质")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button("关闭") {
                    session.stop()
                    dismiss()
                }
            }
            .padding(16)

            ZStack {
                PlayerSurface(session: session)
                if loading {
                    ProgressView("正在获取最高画质")
                } else if let errorText = errorText ?? session.errorText {
                    Text(errorText).foregroundStyle(.white)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.black)

            HStack(spacing: 16) {
                Picker("画质", selection: qualityBinding) {
                    ForEach(qualities) { quality in
                        Text(quality.name).tag(Optional(quality))
                    }
                }
                .frame(width: 220)
                if session.lines.count > 1 {
                    Picker("线路", selection: lineBinding) {
                        ForEach(Array(session.lines.enumerated()), id: \.offset) { index, line in
                            Text(line.format == .hls ? "线路 \(index + 1) · HLS" : "线路 \(index + 1) · FLV").tag(index)
                        }
                    }
                    .frame(width: 220)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text(session.qualityName.isEmpty ? "画质确认中" : "当前画质 \(session.qualityName)")
                    Text(session.decoderText).foregroundStyle(.secondary)
                }
                .font(.caption)
            }
            .padding(16)
        }
        .task { await start() }
        .onChange(of: accounts.accounts[room.platform]?.cookie ?? "") { _, _ in
            Task { await start() }
        }
        .onDisappear { session.stop() }
    }

    private var qualityBinding: Binding<LiveQuality?> {
        Binding(
            get: { selectedQuality },
            set: { quality in
                selectedQuality = quality
                if let quality { Task { await play(quality) } }
            }
        )
    }

    private var lineBinding: Binding<Int> {
        Binding(
            get: { session.lineIndex },
            set: { session.selectLine($0) }
        )
    }

    private func start() async {
        loading = true
        errorText = nil
        do {
            let site = SiteRegistry.site(for: room.platform)
            let fresh = try await site.detail(for: room)
            detail = fresh
            library.remember(fresh)
            guard fresh.isLive else { throw SiteError.message("这个房间当前没有开播") }
            let list = try await site.qualities(for: fresh)
            qualities = list.sorted { $0.sort > $1.sort }
            guard let best = SiteRegistry.highestQuality(in: qualities) else {
                throw SiteError.message("没有可用画质")
            }
            selectedQuality = best
            await play(best)
        } catch {
            errorText = error.localizedDescription
        }
        loading = false
    }

    private func play(_ quality: LiveQuality) async {
        loading = true
        errorText = nil
        do {
            let site = SiteRegistry.site(for: room.platform)
            let resolution = try await site.resolve(room: detail ?? room, quality: quality)
            // Refreshing the same 原画 must not stop and flush a picture that is
            // already playing, or the viewer sees a black stall.
            let alreadyShowingSameQuality = lastQuality?.id == quality.id
                && lastResolution?.appliedQualityName == resolution.appliedQualityName
                && session.qualityName == resolution.appliedQualityName
                && session.errorText == nil
            if alreadyShowingSameQuality {
                lastResolution = resolution
                lastQuality = quality
            } else {
                session.play(resolution: resolution)
                lastResolution = resolution
                lastQuality = quality
            }
            if let granted = qualities.first(where: { $0.name == resolution.appliedQualityName }) {
                selectedQuality = granted
            }
        } catch {
            errorText = error.localizedDescription
        }
        loading = false
    }
}

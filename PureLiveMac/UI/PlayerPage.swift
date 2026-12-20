import AppKit
import SwiftUI

struct PlayerPage: View {
    let room: LiveRoom
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var accounts: AccountStore
    @Environment(\.openSettings) private var openSettings
    @StateObject private var session = PlaybackSession()
    @State private var detail: LiveRoom?
    @State private var qualities: [LiveQuality] = []
    @State private var selectedQuality: LiveQuality?
    @State private var loading = true
    @State private var errorText: String?
    @State private var offline = false
    @State private var controlsVisible = true
    @State private var hideTask: Task<Void, Never>?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if offline {
                offlinePage
            } else {
                PlayerSurface(session: session)
                    .ignoresSafeArea()

                if loading {
                    ProgressView("正在进入直播间")
                        .controlSize(.regular)
                        .tint(.white)
                        .foregroundStyle(.white)
                } else if let message = errorText ?? session.errorText {
                    failurePage(message)
                }

                if controlsVisible {
                    overlay
                        .transition(.opacity)
                }
            }
        }
        .background(WindowAccessor())
        .contentShape(Rectangle())
        .onContinuousHover { phase in
            if case .active = phase {
                revealControls()
            }
        }
        .onAppear { revealControls() }
        .task { await start() }
        .onChange(of: accounts.accounts[room.platform]?.cookie ?? "") { _, _ in
            Task { await start() }
        }
        .onDisappear {
            hideTask?.cancel()
            session.stop()
        }
        .onReceive(NotificationCenter.default.publisher(for: .pureLiveTogglePause)) { _ in
            guard !offline else { return }
            session.togglePaused()
            revealControls()
        }
        .onReceive(NotificationCenter.default.publisher(for: .pureLiveToggleFullScreen)) { _ in
            NSApp.keyWindow?.toggleFullScreen(nil)
        }
        .focusable()
        .onKeyPress(.space) {
            guard !offline else { return .ignored }
            session.togglePaused()
            revealControls()
            return .handled
        }
        .navigationTitle(windowTitle)
    }

    private var overlay: some View {
        VStack {
            topBar
            Spacer()
            bottomBar
        }
        .padding(18)
        .background(
            LinearGradient(
                colors: [.black.opacity(0.55), .clear, .clear, .black.opacity(0.62)],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea()
            .allowsHitTesting(false)
        )
    }

    private var topBar: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(detail?.title ?? room.title)
                    .font(.headline)
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Text(detail?.nick ?? room.nick)
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.75))
            }
            Spacer()
            Button(library.isFavorite(detail ?? room) ? "已关注" : "关注") {
                library.toggleFavorite(detail ?? room)
            }
            .buttonStyle(.bordered)
            .tint(.white)
        }
    }

    private var bottomBar: some View {
        HStack(spacing: 14) {
            Button {
                session.togglePaused()
            } label: {
                Image(systemName: session.isPaused ? "play.fill" : "pause.fill")
                    .frame(width: 18)
            }
            .help(session.isPaused ? "继续" : "暂停")

            Image(systemName: session.volume == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill")
                .foregroundStyle(.white)
            Slider(
                value: Binding(
                    get: { Double(session.volume) },
                    set: { session.setVolume(Float($0)) }
                ),
                in: 0...1
            )
            .frame(width: 90)

            Menu(qualityTitle) {
                ForEach(qualities) { quality in
                    Button {
                        selectedQuality = quality
                        Task { await play(quality) }
                    } label: {
                        if quality.id == selectedQuality?.id {
                            Label(quality.name, systemImage: "checkmark")
                        } else {
                            Text(quality.name)
                        }
                    }
                }
            }

            if qualityNote != nil {
                Text(qualityNote ?? "")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.8))
            }

            if showLoginHint {
                Button("登录后可再试") {
                    openSettings()
                }
                .buttonStyle(.plain)
                .foregroundStyle(.white)
                .font(.caption)
            }

            if session.lines.count > 1 {
                Menu("线路 \(session.lineIndex + 1)") {
                    ForEach(Array(session.lines.enumerated()), id: \.offset) { index, _ in
                        Button(index == 0 ? "线路 \(index + 1)" : "线路 \(index + 1) · 备用") {
                            session.selectLine(index)
                        }
                    }
                }
            }

            Spacer()

            Button {
                NSApp.keyWindow?.toggleFullScreen(nil)
            } label: {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
            }
            .help("全屏")
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.black.opacity(0.42), in: Capsule())
    }

    private var offlinePage: some View {
        VStack(spacing: 12) {
            coverThumb
            Text(detail?.nick ?? room.nick)
                .font(.title3.weight(.semibold))
            Text(detail?.title ?? room.title)
                .foregroundStyle(.secondary)
            Text("这个房间当前没有开播")
                .foregroundStyle(.secondary)
            Button(library.isFavorite(detail ?? room) ? "已关注" : "关注") {
                library.toggleFavorite(detail ?? room)
            }
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func failurePage(_ message: String) -> some View {
        VStack(spacing: 12) {
            Text(message)
                .multilineTextAlignment(.center)
            HStack {
                Button("重试") {
                    Task { await start() }
                }
                if session.lines.count > 1 {
                    Button("换一条线路") {
                        let next = (session.lineIndex + 1) % session.lines.count
                        session.selectLine(next)
                    }
                }
            }
        }
        .foregroundStyle(.white)
        .padding(24)
    }

    @ViewBuilder
    private var coverThumb: some View {
        AsyncImage(url: URL(string: (detail ?? room).cover)) { phase in
            if case .success(let image) = phase {
                image.resizable().scaledToFill()
            } else {
                Rectangle().fill(.white.opacity(0.08))
            }
        }
        .frame(width: 240, height: 135)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private var windowTitle: String {
        let nick = detail?.nick ?? room.nick
        let title = detail?.title ?? room.title
        return nick.isEmpty ? title : "\(nick) - \(title)"
    }

    private var qualityTitle: String {
        if !session.qualityName.isEmpty { return session.qualityName }
        return selectedQuality?.name ?? "画质"
    }

    private var qualityNote: String? {
        guard let selectedQuality, !session.qualityName.isEmpty, selectedQuality.name != session.qualityName else {
            return nil
        }
        return "当前为\(session.qualityName)"
    }

    private var showLoginHint: Bool {
        guard !accounts.isLoggedIn(room.platform) else { return false }
        if qualityNote != nil { return true }
        guard let best = SiteRegistry.highestQuality(in: qualities), !session.qualityName.isEmpty else {
            return false
        }
        return best.name != session.qualityName
    }

    private func revealControls() {
        controlsVisible = true
        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(nanoseconds: 2_600_000_000)
            guard !Task.isCancelled else { return }
            if errorText == nil, session.errorText == nil, !loading {
                controlsVisible = false
            }
        }
    }

    private func start() async {
        loading = true
        errorText = nil
        offline = false
        do {
            let site = SiteRegistry.site(for: room.platform)
            let fresh = try await site.detail(for: room)
            detail = fresh
            library.remember(fresh)
            guard fresh.isLive else {
                offline = true
                session.stop()
                loading = false
                return
            }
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
        revealControls()
    }

    private func play(_ quality: LiveQuality) async {
        loading = true
        errorText = nil
        do {
            let site = SiteRegistry.site(for: room.platform)
            let resolution = try await site.resolve(room: detail ?? room, quality: quality)
            session.play(resolution: resolution)
        } catch {
            errorText = error.localizedDescription
        }
        loading = false
        revealControls()
    }
}

private struct WindowAccessor: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            view.window?.titlebarAppearsTransparent = true
            view.window?.backgroundColor = .black
            view.window?.isMovableByWindowBackground = true
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        nsView.window?.titlebarAppearsTransparent = true
        nsView.window?.backgroundColor = .black
    }
}

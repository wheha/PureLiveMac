import SwiftUI

struct RootView: View {
    @EnvironmentObject private var library: LibraryStore
    @State private var selection: SidebarItem = .recommend(.bilibili)
    @State private var lastPlatform: LivePlatform = .bilibili
    @State private var categories: [LivePlatform: [LiveCategory]] = [:]
    @State private var rooms: [LiveRoom] = []
    @State private var searchText = ""
    @State private var searching = false
    @State private var loading = false
    @State private var loadingMore = false
    @State private var page = 1
    @State private var canLoadMore = false
    @State private var errorText: String?
    @State private var openedRooms: [LiveRoom] = []
    @State private var selectedRoomID: String?
    @State private var liveDetails: [String: LiveRoom] = [:]
    @State private var showAccount = false

    var body: some View {
        VStack(spacing: 0) {
            ChromeBar(
                tabs: openedRooms,
                selectedRoomID: selectedRoomID,
                statusText: statusText,
                statusLive: watchingRoom?.isLive == true,
                searchText: $searchText,
                onSelectRecommend: { selectedRoomID = nil },
                onSelectRoom: { selectRoom($0) },
                onCloseRoom: { closeRoom($0) },
                onPlus: { selectedRoomID = nil },
                onSearch: { Task { await search() } },
                onAccount: { showAccount = true }
            )

            HStack(spacing: 0) {
                SidebarView(
                    selection: $selection,
                    favoritesCount: library.favorites.count,
                    historyCount: library.history.count,
                    openedRooms: openedRooms,
                    selectedRoomID: selectedRoomID,
                    categories: categories[sidebarPlatform] ?? [],
                    platform: sidebarPlatform,
                    onOpenRoom: { selectRoom($0) }
                )

                content
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(ChromeTheme.content)
            }
        }
        .background(ChromeTheme.chrome)
        .background(WindowChromeInstaller())
        .preferredColorScheme(.dark)
        .ignoresSafeArea(.container, edges: .top)
        .popover(isPresented: $showAccount) {
            VStack(alignment: .leading, spacing: 8) {
                Text("账号")
                    .font(.headline)
                Text("当前还没有登录。未登录也可以看推荐和直播。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(16)
            .frame(width: 240)
        }
        .task { await loadCategories() }
        .task(id: selection) {
            selectedRoomID = nil
            searching = false
            await reload(reset: true)
        }
        .task {
            guard ScreenshotDemo.enabled else { return }
            await runScreenshotDemo()
        }
        .onChange(of: selection) { _, newValue in
            if case .recommend(let platform) = newValue { lastPlatform = platform }
            if case .area(let area) = newValue { lastPlatform = area.platform }
        }
    }

    @ViewBuilder
    private var content: some View {
        if let room = watchingRoom {
            PlayerPage(room: room) { fresh in
                liveDetails[fresh.id] = fresh
                if let index = openedRooms.firstIndex(where: { $0.id == fresh.id }) {
                    openedRooms[index] = fresh
                }
            }
            .id(room.id)
        } else {
            browse
        }
    }

    @ViewBuilder
    private var browse: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(browseTitle)
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(ChromeTheme.text)
                Spacer()
                Text(countLabel)
                    .font(.system(size: 12))
                    .foregroundStyle(ChromeTheme.muted)
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)
            .padding(.bottom, 8)

            if loading && rooms.isEmpty {
                ProgressView("正在加载")
                    .tint(.white)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let errorText, rooms.isEmpty {
                statusPage(title: "暂时无法加载", message: errorText)
            } else if rooms.isEmpty {
                statusPage(title: emptyTitle, message: emptyMessage)
            } else {
                CoverWall(
                    rooms: rooms,
                    favorite: { library.isFavorite($0) },
                    onOpen: { openRoom($0) },
                    onFavorite: { library.toggleFavorite($0) },
                    onReachEnd: { Task { await loadMore() } }
                )
                if loadingMore {
                    ProgressView()
                        .padding(.bottom, 12)
                }
            }
        }
    }

    private var watchingRoom: LiveRoom? {
        guard let selectedRoomID else { return nil }
        return liveDetails[selectedRoomID] ?? openedRooms.first { $0.id == selectedRoomID }
    }

    private var statusText: String {
        if let room = watchingRoom {
            if room.isLive {
                if room.watching.isEmpty { return "直播中" }
                return "直播中 · \(room.watching)"
            }
            return room.statusTitle.isEmpty ? "未开播" : room.statusTitle
        }
        if searching {
            let keyword = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
            return keyword.isEmpty ? "搜索" : "搜索 · \(keyword)"
        }
        return browseStatus
    }

    private var browseStatus: String {
        switch selection {
        case .recommend(let platform): return "\(platform.title) · 推荐"
        case .favorites: return "关注"
        case .history: return "最近看过"
        case .area(let area): return "\(area.platform.title) · \(area.areaName)"
        }
    }

    private var browseTitle: String {
        if searching {
            let keyword = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
            return keyword.isEmpty ? "搜索" : "搜索：\(keyword)"
        }
        switch selection {
        case .recommend: return "推荐"
        case .favorites: return "关注"
        case .history: return "最近看过"
        case .area(let area): return area.areaName
        }
    }

    private var countLabel: String {
        rooms.isEmpty ? "" : "\(rooms.count) 个房间"
    }

    private var emptyTitle: String {
        switch selection {
        case .favorites: return "还没有关注"
        case .history: return "还没有观看记录"
        default: return searching ? "没有搜到直播间" : "这里暂时没有直播"
        }
    }

    private var emptyMessage: String {
        switch selection {
        case .favorites: return "在推荐或分区里点星标，关注的房间会出现在这里。"
        case .history: return "打开一个直播间后，会出现在这里。"
        default: return searching ? "可以换个关键词再找。" : "可以刷新，或换一个分区看看。"
        }
    }

    private var sidebarPlatform: LivePlatform {
        switch selection {
        case .recommend(let platform): return platform
        case .area(let area): return area.platform
        case .favorites, .history: return lastPlatform
        }
    }

    private var supportsPaging: Bool {
        switch selection {
        case .recommend, .area: return !searching
        case .favorites, .history: return false
        }
    }

    private func statusPage(title: String, message: String) -> some View {
        VStack(spacing: 8) {
            Text(title)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(ChromeTheme.text)
            Text(message)
                .font(.system(size: 13))
                .foregroundStyle(ChromeTheme.muted)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: 360)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func openRoom(_ room: LiveRoom) {
        if !openedRooms.contains(where: { $0.id == room.id }) {
            openedRooms.append(room)
        }
        selectedRoomID = room.id
        library.remember(room)
    }

    private func selectRoom(_ room: LiveRoom) {
        if !openedRooms.contains(where: { $0.id == room.id }) {
            openedRooms.append(room)
        }
        selectedRoomID = room.id
    }

    private func closeRoom(_ room: LiveRoom) {
        openedRooms.removeAll { $0.id == room.id }
        liveDetails[room.id] = nil
        if selectedRoomID == room.id {
            selectedRoomID = openedRooms.last?.id
        }
    }

    private func loadCategories() async {
        for platform in LivePlatform.allCases {
            categories[platform] = (try? await SiteRegistry.site(for: platform).categories()) ?? []
        }
    }

    private func reload(reset: Bool) async {
        if reset {
            page = 1
            canLoadMore = false
        }
        loading = rooms.isEmpty
        errorText = nil
        defer { loading = false }
        do {
            let fetched = try await fetchRooms(page: 1)
            rooms = fetched
            canLoadMore = supportsPaging && !fetched.isEmpty
            page = 1
        } catch {
            rooms = []
            errorText = error.localizedDescription
        }
    }

    private func loadMore() async {
        guard canLoadMore, !loadingMore, !searching else { return }
        loadingMore = true
        defer { loadingMore = false }
        let next = page + 1
        do {
            let fetched = try await fetchRooms(page: next)
            let existing = Set(rooms.map(\.id))
            let added = fetched.filter { !existing.contains($0.id) }
            rooms.append(contentsOf: added)
            page = next
            canLoadMore = !added.isEmpty
        } catch {
            canLoadMore = false
        }
    }

    private func fetchRooms(page: Int) async throws -> [LiveRoom] {
        switch selection {
        case .recommend(let platform):
            return try await SiteRegistry.site(for: platform).recommend(page: page)
        case .favorites:
            return library.favorites
        case .history:
            return library.history
        case .area(let area):
            return try await SiteRegistry.site(for: area.platform).rooms(in: area, page: page)
        }
    }

    private func search() async {
        let keyword = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        selectedRoomID = nil
        guard !keyword.isEmpty else {
            searching = false
            await reload(reset: true)
            return
        }
        searching = true
        loading = true
        errorText = nil
        defer { loading = false }
        var found: [LiveRoom] = []
        for platform in LivePlatform.allCases {
            if let items = try? await SiteRegistry.site(for: platform).search(keyword, page: 1) {
                found.append(contentsOf: items)
            }
        }
        rooms = found
        canLoadMore = false
        if found.isEmpty { errorText = "没有搜到直播间" }
    }

    private func runScreenshotDemo() async {
        for _ in 0..<40 {
            if rooms.count >= 2 { break }
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        ScreenshotDemo.capture(named: "01-browse.png")

        let liveRooms = rooms.filter(\.isLive)
        let picks = Array((liveRooms.isEmpty ? rooms : liveRooms).prefix(2))
        guard picks.count == 2 else {
            ScreenshotDemo.capture(named: "02-browse-not-enough-rooms.png")
            NSApp.terminate(nil)
            return
        }

        openRoom(picks[0])
        try? await Task.sleep(nanoseconds: 6_000_000_000)
        ScreenshotDemo.capture(named: "02-watch-first-room.png")

        selectedRoomID = nil
        try? await Task.sleep(nanoseconds: 800_000_000)
        openRoom(picks[1])
        try? await Task.sleep(nanoseconds: 6_000_000_000)
        ScreenshotDemo.capture(named: "03-two-room-tabs.png")

        selectRoom(picks[0])
        try? await Task.sleep(nanoseconds: 4_000_000_000)
        ScreenshotDemo.capture(named: "04-switch-tab.png")

        closeRoom(picks[0])
        try? await Task.sleep(nanoseconds: 4_000_000_000)
        ScreenshotDemo.capture(named: "05-after-close.png")

        try? await Task.sleep(nanoseconds: 500_000_000)
        NSApp.terminate(nil)
    }
}

import AppKit
import SwiftUI

enum SidebarItem: Hashable {
    case recommend(LivePlatform)
    case favorites
    case history
    case area(LiveArea)
}

struct SearchSection: Identifiable {
    var platform: LivePlatform
    var rooms: [LiveRoom]
    var errorText: String?
    var id: String { platform.rawValue }
}

struct RootView: View {
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    @State private var selection: SidebarItem = .recommend(.bilibili)
    @State private var lastPlatform: LivePlatform = .bilibili
    @State private var categories: [LivePlatform: [LiveCategory]] = [:]
    @State private var rooms: [LiveRoom] = []
    @State private var searchText = ""
    @State private var searchSections: [SearchSection] = []
    @State private var searching = false
    @State private var loading = false
    @State private var loadingMore = false
    @State private var page = 1
    @State private var canLoadMore = false
    @State private var errorText: String?
    @State private var bannerText: String?
    @State private var didChooseStart = false

    var body: some View {
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: 188, ideal: 212)
        } detail: {
            detail
        }
        .searchable(text: $searchText, placement: .toolbar, prompt: "搜索直播间")
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    Task { await refresh() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .help("刷新")
                .keyboardShortcut("r", modifiers: .command)

                Button {
                    openSettings()
                } label: {
                    Image(systemName: "person.crop.circle")
                }
                .help("账号")
            }
        }
        .task { await loadCategories(for: sidebarPlatform) }
        .task(id: selection) {
            guard searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            await reload(reset: true)
        }
        .onAppear {
            if !didChooseStart {
                didChooseStart = true
                if !library.favorites.isEmpty {
                    selection = .favorites
                }
            }
        }
        .onChange(of: searchText) { _, newValue in
            Task { await handleSearchChange(newValue) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .pureLiveRefresh)) { _ in
            Task { await refresh() }
        }
        .onChange(of: selection) { _, newValue in
            if case .recommend(let platform) = newValue { lastPlatform = platform }
            if case .area(let area) = newValue { lastPlatform = area.platform }
        }
    }

    private var sidebar: some View {
        List(selection: $selection) {
            Section("资料库") {
                Label("关注", systemImage: "star").tag(SidebarItem.favorites)
                Label("历史", systemImage: "clock").tag(SidebarItem.history)
            }
            Section("平台") {
                ForEach(LivePlatform.allCases) { platform in
                    Label(platform.title, systemImage: "play.rectangle").tag(SidebarItem.recommend(platform))
                }
            }
            if let categories = categories[sidebarPlatform], !categories.isEmpty {
                Section(sidebarPlatform.title) {
                    ForEach(categories) { category in
                        DisclosureGroup(category.name) {
                            ForEach(category.children) { area in
                                Text(area.areaName).tag(SidebarItem.area(area))
                            }
                        }
                    }
                }
            }
        }
        .listStyle(.sidebar)
    }

    private var detail: some View {
        VStack(spacing: 0) {
            if let bannerText {
                HStack {
                    Text(bannerText)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("重试") { Task { await refresh() } }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 8)
            }

            Group {
                if searching {
                    searchContent
                } else if loading && rooms.isEmpty {
                    ProgressView("正在加载")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let errorText, rooms.isEmpty {
                    statusPage(title: "暂时无法加载", message: errorText, actionTitle: "重试") {
                        Task { await reload(reset: true) }
                    }
                } else if rooms.isEmpty {
                    emptyPage
                } else {
                    roomGrid(rooms, showLoadMore: canLoadMore)
                }
            }
        }
        .navigationTitle(title)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    @ViewBuilder
    private var searchContent: some View {
        if loading && searchSections.isEmpty {
            ProgressView("正在搜索")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if searchSections.allSatisfy({ $0.rooms.isEmpty }) {
            statusPage(
                title: "没有搜到直播间",
                message: "可以换个关键词，或改到具体平台再找。",
                actionTitle: nil,
                action: nil
            )
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 22) {
                    ForEach(searchSections) { section in
                        VStack(alignment: .leading, spacing: 10) {
                            Text(section.platform.title)
                                .font(.headline)
                            if let errorText = section.errorText, section.rooms.isEmpty {
                                Text(errorText)
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                            } else {
                                LazyVGrid(columns: gridColumns, spacing: 18) {
                                    ForEach(section.rooms) { room in
                                        card(room)
                                    }
                                }
                            }
                        }
                    }
                }
                .padding(20)
            }
        }
    }

    private var emptyPage: some View {
        switch selection {
        case .favorites:
            return statusPage(title: "还没有关注", message: "在推荐或分区里点星标，关注的房间会出现在这里。", actionTitle: nil, action: nil)
        case .history:
            return statusPage(title: "还没有观看记录", message: "打开一个直播间后，会出现在这里。", actionTitle: nil, action: nil)
        default:
            return statusPage(title: "这里暂时没有直播", message: "可以刷新，或换一个分区看看。", actionTitle: "刷新") {
                Task { await reload(reset: true) }
            }
        }
    }

    private func roomGrid(_ rooms: [LiveRoom], showLoadMore: Bool) -> some View {
        ScrollView {
            LazyVGrid(columns: gridColumns, spacing: 18) {
                ForEach(rooms) { room in
                    card(room)
                        .onAppear {
                            if showLoadMore, room.id == rooms.last?.id {
                                Task { await loadMore() }
                            }
                        }
                }
            }
            .padding(20)
            if loadingMore {
                ProgressView()
                    .padding(.bottom, 20)
            }
        }
    }

    private func card(_ room: LiveRoom) -> some View {
        RoomCard(room: room, favorite: library.isFavorite(room)) {
            openWindow(value: room)
        } onFavorite: {
            library.toggleFavorite(room)
        }
    }

    private func statusPage(title: String, message: String, actionTitle: String?, action: (() -> Void)?) -> some View {
        VStack(spacing: 10) {
            Text(title)
                .font(.title3.weight(.semibold))
            Text(message)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .padding(.top, 4)
            }
        }
        .frame(maxWidth: 360)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
    }

    private var gridColumns: [GridItem] {
        [GridItem(.adaptive(minimum: 220, maximum: 280), spacing: 18)]
    }

    private var sidebarPlatform: LivePlatform {
        switch selection {
        case .recommend(let platform): return platform
        case .area(let area): return area.platform
        case .favorites, .history: return lastPlatform
        }
    }

    private var title: String {
        if searching {
            let keyword = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
            return keyword.isEmpty ? "搜索" : "搜索：\(keyword)"
        }
        switch selection {
        case .recommend(let platform): return "\(platform.title)推荐"
        case .favorites: return "关注"
        case .history: return "历史"
        case .area(let area): return "\(area.platform.title) · \(area.areaName)"
        }
    }

    private func loadCategories(for platform: LivePlatform) async {
        if categories[platform] != nil { return }
        categories[platform] = (try? await SiteRegistry.site(for: platform).categories()) ?? []
    }

    private func refresh() async {
        if searching {
            await search(searchText)
        } else {
            await reload(reset: true)
        }
    }

    private func handleSearchChange(_ text: String) async {
        let keyword = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if keyword.isEmpty {
            searching = false
            searchSections = []
            await reload(reset: rooms.isEmpty)
            return
        }
        try? await Task.sleep(nanoseconds: 280_000_000)
        guard searchText.trimmingCharacters(in: .whitespacesAndNewlines) == keyword else { return }
        await search(keyword)
    }

    private func reload(reset: Bool) async {
        await loadCategories(for: sidebarPlatform)
        if reset {
            page = 1
            canLoadMore = false
        }
        if rooms.isEmpty { loading = true }
        errorText = nil
        bannerText = nil
        defer { loading = false }
        do {
            let fetched = try await fetchRooms(page: 1)
            rooms = fetched
            canLoadMore = supportsPaging && !fetched.isEmpty
            page = 1
            if selection == .favorites {
                rooms = sortLiveFirst(fetched)
                await refreshVisibleRooms()
            }
        } catch {
            if rooms.isEmpty {
                errorText = error.localizedDescription
            } else {
                bannerText = error.localizedDescription
            }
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
            bannerText = error.localizedDescription
        }
    }

    private var supportsPaging: Bool {
        switch selection {
        case .recommend, .area: return true
        case .favorites, .history: return false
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

    private func search(_ raw: String) async {
        let keyword = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else { return }
        searching = true
        loading = true
        bannerText = nil
        defer { loading = false }
        var sections: [SearchSection] = []
        for platform in LivePlatform.allCases {
            do {
                let items = try await SiteRegistry.site(for: platform).search(keyword, page: 1)
                sections.append(SearchSection(platform: platform, rooms: items, errorText: nil))
            } catch {
                sections.append(SearchSection(platform: platform, rooms: [], errorText: error.localizedDescription))
            }
        }
        searchSections = sections
    }

    private func refreshVisibleRooms() async {
        var updated: [LiveRoom] = []
        for room in rooms {
            if let fresh = try? await SiteRegistry.site(for: room.platform).detail(for: room) {
                library.refreshFavorite(fresh)
                updated.append(fresh)
            } else {
                updated.append(room)
            }
        }
        rooms = sortLiveFirst(updated)
    }

    private func sortLiveFirst(_ rooms: [LiveRoom]) -> [LiveRoom] {
        rooms.sorted { lhs, rhs in
            if lhs.isLive != rhs.isLive { return lhs.isLive && !rhs.isLive }
            return false
        }
    }
}

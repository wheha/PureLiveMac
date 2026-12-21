import SwiftUI

enum BrowseSection: Hashable {
    case home
    case live
    case favorites
    case history
}

enum CategoryChip: Hashable, Identifiable {
    case recommend
    case category(LiveCategory)

    var id: String {
        switch self {
        case .recommend: return "recommend"
        case .category(let category): return category.id
        }
    }

    var title: String {
        switch self {
        case .recommend: return "推荐"
        case .category(let category): return category.name
        }
    }
}

struct RootView: View {
    @EnvironmentObject private var library: LibraryStore
    @State private var rail: RailItem = .home
    @State private var platform: LivePlatform = .bilibili
    @State private var chip: CategoryChip = .recommend
    @State private var categories: [LivePlatform: [LiveCategory]] = [:]
    @State private var rooms: [LiveRoom] = []
    @State private var searchText = ""
    @State private var searching = false
    @State private var loading = false
    @State private var errorText: String?
    @State private var openedRoom: LiveRoom?
    @State private var showSidebar = true
    @State private var showLoginHint = false
    @State private var forcedTooltip: RailItem?

    var body: some View {
        ZStack(alignment: .top) {
            HStack(spacing: 0) {
                IconRail(selection: rail, forcedTooltip: forcedTooltip) { item in
                    selectRail(item)
                }
                .zIndex(40)
                if openedRoom == nil, showSidebar {
                    categorySidebar
                        .zIndex(1)
                }
                if let room = openedRoom {
                    PlayerPage(room: room, onBack: closeRoom)
                        .environmentObject(library)
                        .padding(.top, 44)
                } else {
                    browseContent
                        .padding(.top, 44)
                }
            }
            topBar
                .zIndex(10)
        }
        .background(WhiteTheme.canvas)
        .background(WindowChromeInstaller())
        .ignoresSafeArea(.container, edges: .top)
        .preferredColorScheme(.light)
        .alert("登录", isPresented: $showLoginHint) {
            Button("好", role: .cancel) {}
        } message: {
            Text("这一版还没有接入平台登录，未登录也可以看直播。")
        }
        .task { await loadCategories() }
        .task(id: reloadKey) { await reload() }
        .task { await runScreenshotDemoIfNeeded() }
    }

    private var reloadKey: String {
        "\(rail.rawValue)-\(platform.rawValue)-\(chip.id)-\(searching)"
    }

    private var topBar: some View {
        HStack(spacing: 14) {
            Color.clear.frame(width: 68, height: 28)
            if openedRoom != nil {
                Button {
                    closeRoom()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.left")
                        Text("返回选台")
                    }
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(WhiteTheme.text)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(WhiteTheme.chip)
                    .clipShape(Capsule())
                }
                .buttonStyle(.plain)
            } else {
                Button {
                    showSidebar.toggle()
                } label: {
                    Image(systemName: "line.3.horizontal")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(WhiteTheme.text)
                        .frame(width: 32, height: 32)
                }
                .buttonStyle(.plain)
                .help("分类")

                platformTabs
            }

            Spacer()

            Button {
                showLoginHint = true
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "person.crop.circle")
                    Text("登录")
                }
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(WhiteTheme.loginText)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(WhiteTheme.loginFill)
                .clipShape(Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(.leading, 16)
        .padding(.trailing, 16)
        .frame(height: 36)
        .background(Color.clear)
        .background(WindowDragRegion())
    }

    private var platformTabs: some View {
        HStack(spacing: 6) {
            ForEach(LivePlatform.sidebarOrder) { item in
                Button {
                    selectPlatform(item)
                } label: {
                    HStack(spacing: 6) {
                        Text(item.badgeLetter)
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 18, height: 18)
                            .background(item.badgeColor)
                            .clipShape(Circle())
                        Text(item.title)
                            .font(.system(size: 12, weight: platform == item ? .semibold : .regular))
                            .foregroundStyle(platform == item ? Color.white : WhiteTheme.text)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(platform == item ? WhiteTheme.chipSelected : WhiteTheme.chip)
                    .clipShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var categorySidebar: some View {
        VStack(alignment: .leading, spacing: 10) {
            searchField
                .padding(.horizontal, 12)
                .padding(.top, 44)
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(chips) { item in
                        Button {
                            chip = item
                            searching = false
                            if rail == .favorites || rail == .history {
                                rail = .home
                            }
                        } label: {
                            Text(item.title)
                                .font(.system(size: 13, weight: chip == item ? .semibold : .regular))
                                .foregroundStyle(chip == item ? Color.white : WhiteTheme.text)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(chip == item ? WhiteTheme.chipSelected : Color.clear)
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 16)
            }
        }
        .frame(width: 196)
        .background(WhiteTheme.sidebar)
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            TextField("搜索直播间或主播", text: $searchText)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .onSubmit { Task { await search() } }
            Button {
                Task { await search() }
            } label: {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(WhiteTheme.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(WhiteTheme.canvas)
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(WhiteTheme.line, lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var browseContent: some View {
        VStack(spacing: 0) {
            if loading && rooms.isEmpty {
                ProgressView("正在加载")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let errorText, rooms.isEmpty {
                Text(errorText)
                    .foregroundStyle(WhiteTheme.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if rooms.isEmpty {
                Text(emptyText)
                    .foregroundStyle(WhiteTheme.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 236), spacing: 18)], spacing: 24) {
                        ForEach(rooms) { room in
                            RoomCard(room: room, favorite: library.isFavorite(room)) {
                                open(room)
                            } onFavorite: {
                                library.toggleFavorite(room)
                            }
                        }
                    }
                    .padding(.horizontal, 22)
                    .padding(.top, 8)
                    .padding(.bottom, 28)
                }
            }
        }
        .background(WhiteTheme.canvas)
    }

    private var chips: [CategoryChip] {
        [.recommend] + (categories[platform] ?? []).map { .category($0) }
    }

    private var emptyText: String {
        switch rail {
        case .favorites: return "还没有关注。在推荐或分区里点心形即可关注。"
        case .history: return "还没有观看历史。"
        default: return searching ? "没有搜到直播间" : "这一栏暂时没有直播间"
        }
    }

    private func selectPlatform(_ item: LivePlatform) {
        platform = item
        chip = .recommend
        searching = false
        searchText = ""
        if rail == .favorites || rail == .history {
            rail = .home
        }
    }

    private func selectRail(_ item: RailItem) {
        if openedRoom != nil {
            closeRoom()
        }
        rail = item
        searching = false
        searchText = ""
        if item == .home || item == .live {
            chip = .recommend
        }
    }

    private func open(_ room: LiveRoom) {
        library.remember(room)
        openedRoom = room
    }

    private func closeRoom() {
        openedRoom = nil
    }

    private func loadCategories() async {
        for item in LivePlatform.allCases {
            categories[item] = (try? await SiteRegistry.site(for: item).categories()) ?? []
        }
    }

    private func reload() async {
        if searching { return }
        loading = true
        errorText = nil
        defer { loading = false }
        do {
            switch rail {
            case .favorites:
                rooms = library.favorites
            case .history:
                rooms = library.history
            case .home, .live:
                rooms = try await loadBrowseRooms()
            }
        } catch {
            rooms = []
            errorText = error.localizedDescription
        }
    }

    private func loadBrowseRooms() async throws -> [LiveRoom] {
        let site = SiteRegistry.site(for: platform)
        switch chip {
        case .recommend:
            return try await site.recommend(page: 1)
        case .category(let category):
            if category.children.isEmpty {
                return try await site.recommend(page: 1)
            }
            var collected: [LiveRoom] = []
            var seen = Set<String>()
            for area in category.children.prefix(6) {
                let items = (try? await site.rooms(in: area, page: 1)) ?? []
                for room in items where seen.insert(room.id).inserted {
                    collected.append(room)
                }
                if collected.count >= 30 { break }
            }
            if collected.isEmpty, let first = category.children.first {
                return try await site.rooms(in: first, page: 1)
            }
            return collected
        }
    }

    private func search() async {
        let keyword = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else {
            searching = false
            await reload()
            return
        }
        searching = true
        loading = true
        errorText = nil
        defer { loading = false }
        var found: [LiveRoom] = []
        for item in LivePlatform.allCases {
            if let items = try? await SiteRegistry.site(for: item).search(keyword, page: 1) {
                found.append(contentsOf: items)
            }
        }
        rooms = found
        if found.isEmpty { errorText = "没有搜到直播间" }
    }

    private func runScreenshotDemoIfNeeded() async {
        guard ScreenshotDemo.enabled else { return }
        for _ in 0..<40 {
            if !rooms.isEmpty { break }
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
        try? await Task.sleep(nanoseconds: 3_500_000_000)
        ScreenshotDemo.capture(named: "01-browse.png")
        try? await Task.sleep(nanoseconds: 400_000_000)
        forcedTooltip = .favorites
        try? await Task.sleep(nanoseconds: 500_000_000)
        ScreenshotDemo.capture(named: "03-hover-tooltip.png")
        forcedTooltip = nil
        try? await Task.sleep(nanoseconds: 300_000_000)
        if let room = rooms.first(where: { $0.isLive }) ?? rooms.first {
            open(room)
        }
        try? await Task.sleep(nanoseconds: 14_000_000_000)
        ScreenshotDemo.capture(named: "02-watch.png")
        try? await Task.sleep(nanoseconds: 600_000_000)
        NSApp.terminate(nil)
    }
}

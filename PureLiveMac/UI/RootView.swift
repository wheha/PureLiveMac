import AppKit
import SwiftUI

enum SidebarDestination: Hashable {
    case platform(LivePlatform)
    case favorites
    case history
    case room(String)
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
    @EnvironmentObject private var accounts: AccountStore
    @EnvironmentObject private var preferences: AppPreferences

    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    @State private var activeSection: SidebarDestination = .platform(.bilibili)
    @State private var platform: LivePlatform = .bilibili
    @State private var chip: CategoryChip = .recommend
    @State private var selectedArea: LiveArea?
    @State private var categories: [LivePlatform: [LiveCategory]] = [:]
    @State private var rooms: [LiveRoom] = []
    @State private var searchText = ""
    @State private var searching = false
    @State private var loading = false
    @State private var errorText: String?

    @State private var openedRooms: [LiveRoom] = []
    @State private var selectedRoomID: String?
    @State private var hoveringTabID: String?

    @State private var showAccounts = false
    @State private var showSettings = false

    private var watching: Bool { selectedRoomID != nil }

    private var activeRoom: LiveRoom? {
        guard let selectedRoomID else { return nil }
        return openedRooms.first(where: { $0.id == selectedRoomID })
    }

    private var preferredScheme: ColorScheme? {
        switch preferences.appearanceMode {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }

    private var sidebarSelection: Binding<SidebarDestination?> {
        Binding(
            get: {
                if let selectedRoomID {
                    return .room(selectedRoomID)
                }
                return activeSection
            },
            set: { newValue in
                guard let newValue else { return }
                switch newValue {
                case .platform(let p):
                    selectPlatform(p)
                case .favorites:
                    selectCollection(.favorites)
                case .history:
                    selectCollection(.history)
                case .room(let roomID):
                    selectedRoomID = roomID
                }
            }
        )
    }

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            sidebar
                .navigationSplitViewColumnWidth(min: 204, ideal: 224, max: 268)
        } detail: {
            detailStage
                .background(AppleTheme.canvas)
                .toolbar {
                    toolbarContent
                }
        }
        .searchable(text: $searchText, placement: .toolbar, prompt: "搜索直播间、主播或分区")
        .onSubmit(of: .search) {
            Task { await search() }
        }
        .onChange(of: searchText) { _, newValue in
            if newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, searching {
                searching = false
                Task { await reload() }
            }
        }
        .background(WindowChromeInstaller(appearanceMode: preferences.appearanceMode))
        .preferredColorScheme(preferredScheme)
        .sheet(isPresented: $showAccounts) {
            AccountSheet()
                .environmentObject(accounts)
        }
        .sheet(isPresented: $showSettings) {
            SettingsSheet(showsDoneButton: true)
                .environmentObject(preferences)
        }
        .task { await loadCategories() }
        .task(id: reloadKey) { await reload() }
        .task { await runScreenshotDemoIfNeeded() }
    }

    private var reloadKey: String {
        "\(activeSectionHash)-\(platform.rawValue)-\(chip.id)-\(selectedArea?.id ?? "all")-\(searching)"
    }

    private var activeSectionHash: String {
        switch activeSection {
        case .platform(let p): return "p-\(p.rawValue)"
        case .favorites: return "favorites"
        case .history: return "history"
        case .room(let id): return "room-\(id)"
        }
    }

    // MARK: - Sidebar (macOS Sequoia Vibrancy)

    private var sidebar: some View {
        List(selection: sidebarSelection) {
            Section("平台发现") {
                ForEach(LivePlatform.sidebarOrder) { item in
                    HStack(spacing: 9) {
                        Text(item.badgeLetter)
                            .font(.system(size: 10.5, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 20, height: 20)
                            .background(item.badgeColor)
                            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                        Text(item.title)
                            .font(.system(size: 13, weight: .medium))
                        Spacer()
                        if accounts.isLoggedIn(item) {
                            Circle()
                                .fill(Color.green.opacity(0.85))
                                .frame(width: 6, height: 6)
                                .help("已登录")
                        }
                    }
                    .padding(.vertical, 1.5)
                    .tag(SidebarDestination.platform(item))
                }
            }

            Section("我的") {
                HStack(spacing: 9) {
                    Image(systemName: "heart.fill")
                        .font(.system(size: 12.5))
                        .foregroundStyle(AppleTheme.liveRed)
                        .frame(width: 20)
                    Text("关注")
                        .font(.system(size: 13))
                    Spacer()
                    if !library.favorites.isEmpty {
                        Text("\(library.favorites.count)")
                            .font(.system(size: 11, weight: .medium).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 1.5)
                .tag(SidebarDestination.favorites)

                HStack(spacing: 9) {
                    Image(systemName: "clock.arrow.circlepath")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                        .frame(width: 20)
                    Text("观看历史")
                        .font(.system(size: 13))
                    Spacer()
                    if !library.history.isEmpty {
                        Text("\(library.history.count)")
                            .font(.system(size: 11, weight: .medium).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 1.5)
                .tag(SidebarDestination.history)
            }

            if !openedRooms.isEmpty {
                Section("正在打开") {
                    ForEach(openedRooms) { room in
                        openRoomSidebarRow(room)
                            .tag(SidebarDestination.room(room.id))
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                Divider()
                Button {
                    showAccounts = true
                } label: {
                    HStack(spacing: 9) {
                        Image(systemName: loggedInCount > 0 ? "person.crop.circle.fill" : "person.crop.circle")
                            .font(.system(size: 18))
                            .foregroundStyle(loggedInCount > 0 ? AppleTheme.accentBlue : .secondary)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(loggedInCount > 0 ? "已登录 \(loggedInCount) 个平台" : "登录平台账号")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(AppleTheme.label)
                            Text(loggedInCount > 0 ? "点击管理会话与画质" : "解锁原画 / 4K 高清")
                                .font(.system(size: 10.5))
                                .foregroundStyle(AppleTheme.secondaryLabel)
                        }
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(AppleTheme.tertiaryLabel)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func openRoomSidebarRow(_ room: LiveRoom) -> some View {
        let isCurrent = selectedRoomID == room.id
        return HStack(spacing: 8) {
            Circle()
                .fill(isCurrent ? AppleTheme.liveRed : Color.secondary.opacity(0.45))
                .frame(width: 6.5, height: 6.5)

            VStack(alignment: .leading, spacing: 1.5) {
                Text(room.nick.isEmpty ? room.title : room.nick)
                    .font(.system(size: 12.5, weight: isCurrent ? .semibold : .medium))
                    .lineLimit(1)
                Text(room.title)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            if hoveringTabID == room.id || isCurrent {
                Button {
                    closeTab(room)
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("关闭标签")
            }
        }
        .padding(.vertical, 1.5)
        .onHover { hovering in
            if hovering {
                hoveringTabID = room.id
            } else if hoveringTabID == room.id {
                hoveringTabID = nil
            }
        }
    }

    // MARK: - Detail Stage

    private var detailStage: some View {
        ZStack {
            browseContent
                .opacity(watching ? 0 : 1)
                .allowsHitTesting(!watching)

            ForEach(openedRooms) { room in
                PlayerPage(
                    room: room,
                    isActive: selectedRoomID == room.id,
                    onBack: returnToBrowse,
                    onDetail: { fresh in
                        if let index = openedRooms.firstIndex(where: { $0.id == fresh.id }) {
                            openedRooms[index] = fresh
                        }
                    }
                )
                .environmentObject(library)
                .environmentObject(accounts)
                .environmentObject(preferences)
                .opacity(selectedRoomID == room.id ? 1 : 0)
                .allowsHitTesting(selectedRoomID == room.id)
            }
        }
        .animation(.easeInOut(duration: 0.16), value: selectedRoomID)
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            if let activeRoom {
                HStack(spacing: 10) {
                    Button {
                        returnToBrowse()
                    } label: {
                        Label("返回", systemImage: "chevron.left")
                    }
                    .help("返回浏览 (Esc)")

                    Divider()
                        .frame(height: 16)

                    Text(activeRoom.nick.isEmpty ? activeRoom.title : activeRoom.nick)
                        .font(.system(size: 13.5, weight: .semibold))
                        .lineLimit(1)
                    Text(activeRoom.platform.shortTitle)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(activeRoom.platform.badgeColor)
                        .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                }
            } else {
                Text(sectionTitle)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(AppleTheme.label)
            }
        }

        ToolbarItemGroup(placement: .primaryAction) {
            if !watching {
                Button {
                    Task {
                        if searching {
                            await search()
                        } else {
                            await reload()
                        }
                    }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .keyboardShortcut("r", modifiers: .command)
                .help("刷新列表 (⌘R)")
                .disabled(loading)
            }

            Button {
                showSettings = true
            } label: {
                Image(systemName: "gearshape")
            }
            .keyboardShortcut(",", modifiers: .command)
            .help("设置 (⌘,)")

            Button {
                showAccounts = true
            } label: {
                Image(systemName: loggedInCount > 0 ? "person.crop.circle.fill" : "person.crop.circle")
            }
            .help(loggedInCount > 0 ? "已登录 \(loggedInCount) 个平台" : "登录平台账号")
        }
    }

    // MARK: - Browse Stage

    private var browseContent: some View {
        VStack(spacing: 0) {
            if showsChips {
                VStack(spacing: 0) {
                    chipRow
                    if let subAreas = activeSubAreas, subAreas.count > 1 {
                        subAreaRow(subAreas)
                    }
                    Divider()
                }
                .background(AppleTheme.canvas)
            }

            if loading && rooms.isEmpty {
                VStack(spacing: 12) {
                    ProgressView()
                        .controlSize(.regular)
                    Text("正在加载直播间…")
                        .font(.system(size: 12.5))
                        .foregroundStyle(AppleTheme.secondaryLabel)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let errorText, rooms.isEmpty {
                ContentUnavailableView {
                    Label("加载失败", systemImage: "wifi.exclamationmark")
                } description: {
                    Text(errorText)
                } actions: {
                    Button("重试") {
                        Task {
                            if searching {
                                await search()
                            } else {
                                await reload()
                            }
                        }
                    }
                    .buttonStyle(.borderedProminent)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if rooms.isEmpty {
                ContentUnavailableView(
                    emptyTitle,
                    systemImage: emptyIcon,
                    description: Text(emptyDescription)
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: 252, maximum: 330), spacing: 18)],
                        spacing: 22
                    ) {
                        ForEach(rooms) { room in
                            RoomCard(
                                room: room,
                                favorite: library.isFavorite(room),
                                showPlatformBadge: showsPlatformBadgeOnCards
                            ) {
                                open(room)
                            } onFavorite: {
                                library.toggleFavorite(room)
                            }
                        }
                    }
                    .padding(.horizontal, 22)
                    .padding(.top, 18)
                    .padding(.bottom, 28)
                }
                .refreshable {
                    if searching {
                        await search()
                    } else {
                        await reload()
                    }
                }
            }
        }
        .background(AppleTheme.canvas)
    }

    private var chipRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 7) {
                ForEach(chips) { item in
                    let isSelected = chip == item
                    Button {
                        withAnimation(.snappy(duration: 0.18)) {
                            chip = item
                            selectedArea = nil
                            searching = false
                        }
                    } label: {
                        Text(item.title)
                            .font(.system(size: 12.5, weight: isSelected ? .semibold : .regular))
                            .foregroundStyle(isSelected ? AppleTheme.chipSelectedText : AppleTheme.label)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 5.5)
                            .background(isSelected ? AppleTheme.chipSelectedFill : AppleTheme.chipFill)
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 22)
            .padding(.top, 10)
            .padding(.bottom, activeSubAreas != nil ? 6 : 10)
        }
    }

    private func subAreaRow(_ areas: [LiveArea]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                subAreaChip(title: "全部", selected: selectedArea == nil) {
                    selectedArea = nil
                }
                ForEach(areas.prefix(24)) { area in
                    subAreaChip(title: area.areaName, selected: selectedArea?.id == area.id) {
                        selectedArea = area
                    }
                }
            }
            .padding(.horizontal, 22)
            .padding(.bottom, 10)
        }
    }

    private func subAreaChip(title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button {
            withAnimation(.snappy(duration: 0.16)) {
                action()
            }
        } label: {
            Text(title)
                .font(.system(size: 11.5, weight: selected ? .semibold : .regular))
                .foregroundStyle(selected ? AppleTheme.accentBlue : AppleTheme.secondaryLabel)
                .padding(.horizontal, 10)
                .padding(.vertical, 3.5)
                .background(selected ? AppleTheme.accentBlue.opacity(0.14) : Color.clear)
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(selected ? AppleTheme.accentBlue.opacity(0.3) : AppleTheme.hairline, lineWidth: 0.5)
                )
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    // MARK: - Helpers

    private var loggedInCount: Int {
        LivePlatform.allCases.filter { accounts.isLoggedIn($0) }.count
    }

    private var showsChips: Bool {
        if searching { return false }
        if case .platform = activeSection { return true }
        return false
    }

    private var showsPlatformBadgeOnCards: Bool {
        if searching { return true }
        switch activeSection {
        case .favorites, .history: return true
        default: return false
        }
    }

    private var activeSubAreas: [LiveArea]? {
        guard case .category(let category) = chip, category.children.count > 1 else {
            return nil
        }
        return category.children
    }

    private var sectionTitle: String {
        if searching {
            return "搜索：\(searchText.trimmingCharacters(in: .whitespacesAndNewlines))"
        }
        switch activeSection {
        case .platform(let p): return p.title
        case .favorites: return "我的关注"
        case .history: return "观看历史"
        case .room: return "直播播放"
        }
    }

    private var chips: [CategoryChip] {
        [.recommend] + (categories[platform] ?? []).map { .category($0) }
    }

    private var emptyTitle: String {
        if searching { return "没有找到直播间" }
        switch activeSection {
        case .favorites: return "暂无关注主播"
        case .history: return "暂无观看历史"
        default: return "暂时没有直播"
        }
    }

    private var emptyIcon: String {
        if searching { return "magnifyingglass" }
        switch activeSection {
        case .favorites: return "heart"
        case .history: return "clock"
        default: return "tv"
        }
    }

    private var emptyDescription: String {
        if searching { return "试试搜索主播名、房间号或游戏分区。" }
        switch activeSection {
        case .favorites: return "在推荐或分区里悬停封面并点击心形即可关注。"
        case .history: return "观看过的直播间会自动记录在这里。"
        default: return "换个分区或稍后刷新重试。"
        }
    }

    // MARK: - Navigation Actions

    private func selectPlatform(_ item: LivePlatform) {
        platform = item
        activeSection = .platform(item)
        chip = .recommend
        selectedArea = nil
        searching = false
        searchText = ""
        selectedRoomID = nil
    }

    private func selectCollection(_ target: SidebarDestination) {
        activeSection = target
        searching = false
        searchText = ""
        selectedRoomID = nil
    }

    private func open(_ room: LiveRoom) {
        if !openedRooms.contains(where: { $0.id == room.id }) {
            openedRooms.append(room)
        }
        selectedRoomID = room.id
        library.remember(room)
    }

    private func closeTab(_ room: LiveRoom) {
        openedRooms.removeAll { $0.id == room.id }
        if selectedRoomID == room.id {
            selectedRoomID = openedRooms.last?.id
        }
    }

    private func returnToBrowse() {
        selectedRoomID = nil
    }

    // MARK: - Data Loading

    private func loadCategories() async {
        await withTaskGroup(of: (LivePlatform, [LiveCategory]).self) { group in
            for item in LivePlatform.allCases {
                group.addTask {
                    let list = (try? await SiteRegistry.site(for: item).categories()) ?? []
                    return (item, list)
                }
            }
            for await (item, list) in group {
                categories[item] = list
            }
        }
    }

    private func reload() async {
        if searching { return }
        loading = true
        errorText = nil
        defer { loading = false }
        do {
            switch activeSection {
            case .favorites:
                rooms = library.favorites
            case .history:
                rooms = library.history
            case .platform, .room:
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
            if let selectedArea {
                return try await site.rooms(in: selectedArea, page: 1)
            }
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
        selectedRoomID = nil
        guard !keyword.isEmpty else {
            searching = false
            await reload()
            return
        }
        searching = true
        loading = true
        errorText = nil
        defer { loading = false }
        let results = await withTaskGroup(of: [LiveRoom].self) { group in
            for item in LivePlatform.allCases {
                group.addTask {
                    (try? await SiteRegistry.site(for: item).search(keyword, page: 1)) ?? []
                }
            }
            var all: [LiveRoom] = []
            for await batch in group {
                all.append(contentsOf: batch)
            }
            return all
        }
        rooms = results
        if results.isEmpty {
            errorText = "没有搜到与「\(keyword)」相关的直播间"
        }
    }

    private func runScreenshotDemoIfNeeded() async {
        guard ScreenshotDemo.enabled else { return }
        for _ in 0..<40 {
            if rooms.count >= 2 { break }
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        ScreenshotDemo.capture(named: "01-browse.png")
        if let first = rooms.first(where: \.isLive) ?? rooms.first {
            open(first)
            try? await Task.sleep(nanoseconds: 10_000_000_000)
            ScreenshotDemo.capture(named: "02-watch.png")
        }
        try? await Task.sleep(nanoseconds: 500_000_000)
        NSApp.terminate(nil)
    }
}

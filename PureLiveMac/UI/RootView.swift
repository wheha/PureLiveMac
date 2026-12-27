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

private final class WeakWindowBox {
    weak var window: NSWindow?
}

struct RootView: View {
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var accounts: AccountStore
    @EnvironmentObject private var preferences: AppPreferences
    @EnvironmentObject private var commandCenter: AppCommandCenter

    @FocusState private var searchFieldFocused: Bool

    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    @State private var windowBox = WeakWindowBox()
    @State private var isWindowFullScreen = false
    @State private var isVideoFullScreen = false
    @State private var isAlwaysOnTop = false
    @State private var enteredOSFullScreenForVideo = false
    @State private var savedColumnVisibility: NavigationSplitViewVisibility = .all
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
    @State private var pipRoomID: String?

    @State private var showAccounts = false
    @State private var showSettings = false
    @State private var showShortcuts = false
    @State private var libraryRefreshTask: Task<Void, Never>?
    @State private var refreshingLibrary = false

    private var watching: Bool { selectedRoomID != nil }

    private var activeRoom: LiveRoom? {
        guard let selectedRoomID else { return nil }
        return openedRooms.first(where: { $0.id == selectedRoomID })
    }

    private var mountedRooms: [LiveRoom] {
        openedRooms.filter { $0.id == selectedRoomID || $0.id == pipRoomID }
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
                .navigationSplitViewColumnWidth(min: 192, ideal: 212, max: 256)
        } detail: {
            detailStage
                .background(isVideoFullScreen ? Color.black : AppleTheme.canvas)
                .toolbar {
                    toolbarContent
                }
        }
        .background(
            ZStack {
                WindowChromeInstaller(
                    appearanceMode: preferences.appearanceMode,
                    isVideoFullScreen: isVideoFullScreen,
                    isAlwaysOnTop: isAlwaysOnTop,
                    onWindowFullScreenChange: handleWindowFullScreenChange,
                    onWindowResolved: { windowBox.window = $0 }
                )
                WindowShortcutMonitor { stroke, isTextInputFocused, hasAttachedSheet in
                    let context = ShortcutKeyContext(
                        isWatching: watching,
                        isFullScreen: isVideoFullScreen,
                        showsChips: showsChips,
                        isSearching: searching || !searchText.isEmpty,
                        openedRoomCount: openedRooms.count,
                        isTextInputFocused: isTextInputFocused,
                        hasAttachedSheet: hasAttachedSheet
                    )
                    guard let action = ShortcutResolver.resolve(stroke, context: context) else {
                        return false
                    }
                    commandCenter.dispatch(action)
                    return true
                }
            }
            .frame(width: 0, height: 0)
        )
        .preferredColorScheme(preferredScheme)
        .sheet(isPresented: $showAccounts) {
            AccountSheet()
                .environmentObject(accounts)
        }
        .sheet(isPresented: $showSettings) {
            SettingsSheet(showsDoneButton: true)
                .environmentObject(preferences)
        }
        .sheet(isPresented: $showShortcuts) {
            ShortcutsSheet()
        }
        .onAppear {
            wireCommandCenter()
            syncCommandCenterState()
        }
        .onChange(of: rootCommandSyncKey) { _, _ in syncCommandCenterState() }
        .task { await loadAllCategories() }
        .task(id: reloadKey) { await reload(clearFirst: true) }
        .task { await runScreenshotDemoIfNeeded() }
    }

    private struct RootCommandSyncKey: Equatable {
        var selectedRoomID: String?
        var isVideoFullScreen: Bool
        var isAlwaysOnTop: Bool
        var openedRoomCount: Int
        var searchFieldFocused: Bool
        var searching: Bool
        var activeSection: SidebarDestination
        var categoryCount: Int
        var platform: LivePlatform
    }

    private var rootCommandSyncKey: RootCommandSyncKey {
        RootCommandSyncKey(
            selectedRoomID: selectedRoomID,
            isVideoFullScreen: isVideoFullScreen,
            isAlwaysOnTop: isAlwaysOnTop,
            openedRoomCount: openedRooms.count,
            searchFieldFocused: searchFieldFocused,
            searching: searching,
            activeSection: activeSection,
            categoryCount: categories.count,
            platform: platform
        )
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

    // MARK: - Minimalist Sequoia Sidebar

    private var sidebar: some View {
        List(selection: sidebarSelection) {
            Section("发现") {
                ForEach(LivePlatform.sidebarOrder) { item in
                    HStack(spacing: 9) {
                        Circle()
                            .fill(item.badgeColor)
                            .frame(width: 8, height: 8)
                            .frame(width: 16, alignment: .center)
                        Text(item.title)
                            .font(.system(size: 13))
                        Spacer()
                        if accounts.isLoggedIn(item) {
                            Circle()
                                .fill(Color.green.opacity(0.85))
                                .frame(width: 5, height: 5)
                                .help("已登录")
                        }
                    }
                    .padding(.vertical, 1)
                    .tag(SidebarDestination.platform(item))
                }
            }

            Section("资料库") {
                HStack(spacing: 9) {
                    Image(systemName: "heart")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                        .frame(width: 16)
                    Text("关注")
                        .font(.system(size: 13))
                    Spacer()
                    if !library.favorites.isEmpty {
                        Text("\(library.favorites.count)")
                            .font(.system(size: 11).monospacedDigit())
                            .foregroundStyle(.tertiary)
                    }
                }
                .padding(.vertical, 1)
                .tag(SidebarDestination.favorites)

                HStack(spacing: 9) {
                    Image(systemName: "clock")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                        .frame(width: 16)
                    Text("观看历史")
                        .font(.system(size: 13))
                    Spacer()
                    if !library.history.isEmpty {
                        Text("\(library.history.count)")
                            .font(.system(size: 11).monospacedDigit())
                            .foregroundStyle(.tertiary)
                    }
                }
                .padding(.vertical, 1)
                .tag(SidebarDestination.history)
            }

            if !openedRooms.isEmpty {
                Section("正在打开") {
                    ForEach(openedRooms) { room in
                        OpenRoomSidebarRow(
                            room: room,
                            isCurrent: selectedRoomID == room.id,
                            isPiP: pipRoomID == room.id,
                            onClose: { closeTab(room) }
                        )
                        .tag(SidebarDestination.room(room.id))
                    }
                }
            }
        }
        .listStyle(.sidebar)
    }

    // MARK: - Detail Stage (Only mount active or PiP PlayerPage so clicks are NEVER blocked)

    private var detailStage: some View {
        ZStack {
            browseContent
                .opacity(watching ? 0 : 1)
                .allowsHitTesting(!watching)
                .accessibilityHidden(watching)

            ForEach(mountedRooms) { room in
                PlayerPage(
                    room: room,
                    isActive: selectedRoomID == room.id,
                    isFullScreen: isVideoFullScreen,
                    onToggleFullScreen: toggleVideoFullScreen,
                    onBack: returnToBrowse,
                    onDetail: { fresh in
                        let merged = room.merged(with: fresh)
                        if let index = openedRooms.firstIndex(where: { $0.id == merged.id }) {
                            openedRooms[index] = merged
                        }
                        library.updateDetail(merged)
                        if !merged.isLive, !searching, case .platform = activeSection {
                            rooms.removeAll { $0.id == merged.id }
                        } else if !searching, (activeSection == .favorites || activeSection == .history) {
                            let isFavorites = (activeSection == .favorites)
                            let source = isFavorites ? library.favorites : library.history
                            rooms = library.preparedLibraryView(
                                from: source,
                                sortLiveFirst: isFavorites,
                                forceRefresh: false,
                                maxRefreshCount: 0
                            ).display
                        }
                    },
                    onPiPChanged: { active in
                        if active {
                            pipRoomID = room.id
                        } else if pipRoomID == room.id {
                            pipRoomID = nil
                        }
                    }
                )
                .environmentObject(library)
                .environmentObject(accounts)
                .environmentObject(preferences)
                .opacity(selectedRoomID == room.id ? 1 : 0)
                .allowsHitTesting(selectedRoomID == room.id)
                .zIndex(selectedRoomID == room.id ? 10 : -1)
                .ignoresSafeArea(isVideoFullScreen ? .all : [])
            }
        }
        .ignoresSafeArea(isVideoFullScreen ? .all : [])
    }

    // MARK: - Minimal Context-Aware Toolbar

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            if let activeRoom {
                HStack(spacing: 8) {
                    Button {
                        returnToBrowse()
                    } label: {
                        Label("返回", systemImage: "chevron.left")
                    }
                    .help("返回浏览 (⌘[ / Esc)")

                    Text(activeRoom.nick.isEmpty ? activeRoom.title : activeRoom.nick)
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            } else {
                Text(sectionTitle)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(AppleTheme.label)
            }
        }

        ToolbarItemGroup(placement: .primaryAction) {
            if !watching {
                compactSearchField

                Button {
                    Task {
                        if searching {
                            await search()
                        } else {
                            await reload(clearFirst: false)
                        }
                    }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .help("刷新 (⌘R)")
                .disabled(loading || refreshingLibrary)
            }

            if (watching || isAlwaysOnTop) && !isVideoFullScreen {
                Button {
                    toggleAlwaysOnTop()
                } label: {
                    Image(systemName: isAlwaysOnTop ? "pin.fill" : "pin")
                        .foregroundStyle(isAlwaysOnTop ? AppleTheme.accentBlue : .primary)
                }
                .help(isAlwaysOnTop ? "取消窗口置顶 (⌃⌘T)" : "窗口置顶 (⌃⌘T)")
            }

            Button {
                showSettings = true
            } label: {
                Image(systemName: "gearshape")
            }
            .help("设置 (⌘,)")

            Button {
                showAccounts = true
            } label: {
                Image(systemName: loggedInCount > 0 ? "person.crop.circle.fill" : "person.crop.circle")
                    .foregroundStyle(loggedInCount > 0 ? AppleTheme.accentBlue : .primary)
            }
            .help(loggedInCount > 0 ? "已登录 \(loggedInCount) 个平台 (⇧⌘A)" : "登录平台账号 (⇧⌘A)")
        }
    }

    private var compactSearchField: some View {
        HStack(spacing: 5) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
            TextField("搜索直播间", text: $searchText)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .frame(width: 150)
                .focused($searchFieldFocused)
                .onSubmit {
                    Task { await search() }
                }
            if !searchText.isEmpty {
                Button {
                    searchText = ""
                    if searching {
                        searching = false
                        Task { await reload(clearFirst: true) }
                    }
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Color.primary.opacity(0.055))
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(AppleTheme.hairline, lineWidth: 0.5)
        )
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
                .padding(.top, 2)
                .background(AppleTheme.canvas)
                .zIndex(10)
            }

            if loading && rooms.isEmpty {
                VStack(spacing: 10) {
                    ProgressView()
                        .controlSize(.regular)
                    Text("正在加载…")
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
                                await reload(clearFirst: true)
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
                NativeRoomGrid(
                    rooms: rooms,
                    favoriteIDs: Set(library.favorites.map(\.id)),
                    showPlatformBadge: showsPlatformBadgeOnCards,
                    showLiveStatusBadge: showsLiveStatusBadgeOnCards,
                    isCheckingLiveStatus: refreshingLibrary,
                    isActive: !watching,
                    scrollResetKey: reloadKey,
                    onOpen: { room in
                        open(room)
                    },
                    onFavorite: { room in
                        library.toggleFavorite(room)
                        if activeSection == .favorites && !searching {
                            rooms.removeAll { $0.id == room.id }
                        }
                    }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .zIndex(1)
            }
        }
        .background(AppleTheme.canvas)
    }

    private var chipRow: some View {
        NativeChipStrip(
            items: chips.map { ChipStripItem(id: $0.id, title: $0.title) },
            selectedID: chip.id,
            style: .primary,
            isActive: !watching
        ) { id in
            selectChip(id: id)
        }
        .frame(height: 38)
    }

    private func subAreaRow(_ areas: [LiveArea]) -> some View {
        let displayed = Array(areas.prefix(30))
        let items = [ChipStripItem(id: "__all__", title: "全部")] + displayed.map {
            ChipStripItem(id: $0.id, title: $0.areaName)
        }
        return NativeChipStrip(
            items: items,
            selectedID: selectedArea?.id ?? "__all__",
            style: .secondary,
            isActive: !watching
        ) { id in
            selectSubArea(id: id, in: displayed)
        }
        .frame(height: 30)
    }

    private func selectChip(id: String) {
        guard let matched = chips.first(where: { $0.id == id }) else { return }
        chip = matched
        selectedArea = nil
        searching = false
    }

    private func selectSubArea(id: String, in areas: [LiveArea]) {
        if id == "__all__" {
            selectedArea = nil
        } else {
            selectedArea = areas.first(where: { $0.id == id })
        }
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

    private var showsLiveStatusBadgeOnCards: Bool {
        if searching { return true }
        switch activeSection {
        case .favorites, .history: return true
        default: return false
        }
    }

    private var activeSubAreas: [LiveArea]? {
        guard case .category(let category) = chip else {
            return nil
        }
        let filtered = category.children.filter { area in
            !(area.areaId == "0" || (platform == .douyin && area.areaId == category.id))
        }
        return filtered.count > 1 ? filtered : nil
    }

    private var sectionTitle: String {
        if searching {
            return "搜索：\(searchText.trimmingCharacters(in: .whitespacesAndNewlines))"
        }
        switch activeSection {
        case .platform(let p): return p.title
        case .favorites: return "关注"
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
        if searching { return "试试搜索主播名、房间号或分区。" }
        switch activeSection {
        case .favorites: return "悬停直播封面点击心形即可关注。"
        case .history: return "观看过的直播间会记录在这里。"
        default: return "换个分区或稍后刷新重试。"
        }
    }

    // MARK: - Navigation Actions

    private func selectPlatform(_ item: LivePlatform) {
        if isVideoFullScreen { exitVideoFullScreen() }
        cancelLibraryRefresh()
        platform = item
        activeSection = .platform(item)
        chip = .recommend
        selectedArea = nil
        searching = false
        searchText = ""
        selectedRoomID = nil
        if (categories[item] ?? []).isEmpty {
            Task { await loadCategories(for: item) }
        }
    }

    private func selectCollection(_ target: SidebarDestination) {
        if isVideoFullScreen { exitVideoFullScreen() }
        cancelLibraryRefresh()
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
        if pipRoomID == room.id { pipRoomID = nil }
        if selectedRoomID == room.id {
            selectedRoomID = openedRooms.last?.id
            if selectedRoomID == nil && isVideoFullScreen {
                exitVideoFullScreen()
            }
        }
    }

    private func returnToBrowse() {
        if isVideoFullScreen { exitVideoFullScreen() }
        selectedRoomID = nil
    }

    private func wireCommandCenter() {
        commandCenter.onSelectPlatform = { selectPlatform($0) }
        commandCenter.onSelectFavorites = { selectCollection(.favorites) }
        commandCenter.onSelectHistory = { selectCollection(.history) }
        commandCenter.onFocusSearch = { focusSearch() }
        commandCenter.onRefresh = { refreshCurrentView() }
        commandCenter.onReturnToBrowse = { returnToBrowse() }
        commandCenter.onCloseActiveRoom = { closeActiveRoom() }
        commandCenter.onPreviousOpenedRoom = { switchOpenedRoom(step: -1) }
        commandCenter.onNextOpenedRoom = { switchOpenedRoom(step: 1) }
        commandCenter.onPreviousCategory = { cycleCategory(step: -1) }
        commandCenter.onNextCategory = { cycleCategory(step: 1) }
        commandCenter.onExitSearch = { exitSearch() }
        commandCenter.onToggleSidebar = { toggleSidebar() }
        commandCenter.onToggleAlwaysOnTop = { toggleAlwaysOnTop() }
        commandCenter.onOpenSettings = { showSettings = true }
        commandCenter.onOpenAccounts = { showAccounts = true }
        commandCenter.onToggleShortcutsHelp = { showShortcuts.toggle() }
    }

    private func syncCommandCenterState() {
        commandCenter.isWatching = watching
        commandCenter.isVideoFullScreen = isVideoFullScreen
        commandCenter.isAlwaysOnTop = isAlwaysOnTop
        commandCenter.canToggleSidebar = !isVideoFullScreen
        commandCenter.canCycleCategories = !watching && showsChips && !searchFieldFocused && chips.count > 1
        commandCenter.openedRoomCount = openedRooms.count
    }

    private func toggleSidebar() {
        guard !isVideoFullScreen else { return }
        columnVisibility = (columnVisibility == .detailOnly) ? .all : .detailOnly
    }

    private func toggleAlwaysOnTop() {
        guard !isVideoFullScreen else { return }
        isAlwaysOnTop.toggle()
        WindowChromeInstaller.apply(
            to: windowBox.window ?? NSApp.keyWindow,
            appearanceMode: preferences.appearanceMode,
            isVideoFullScreen: isVideoFullScreen,
            isAlwaysOnTop: isAlwaysOnTop
        )
        if watching {
            commandCenter.postPlayerOSD(
                isAlwaysOnTop ? "窗口已置顶" : "已取消窗口置顶",
                systemImage: isAlwaysOnTop ? "pin.fill" : "pin.slash"
            )
        }
    }

    private func focusSearch() {
        if watching {
            returnToBrowse()
        }
        DispatchQueue.main.async {
            searchFieldFocused = true
        }
    }

    private func exitSearch() {
        let wasSearching = searching
        searchText = ""
        searchFieldFocused = false
        (windowBox.window ?? NSApp.keyWindow)?.makeFirstResponder(nil)
        if wasSearching {
            searching = false
            Task { await reload(clearFirst: true) }
        }
    }

    private func refreshCurrentView() {
        if watching {
            commandCenter.onPlayerReload?()
        } else {
            Task {
                if searching {
                    await search()
                } else {
                    await reload(clearFirst: false)
                }
            }
        }
    }

    private func closeActiveRoom() {
        guard let activeRoom else { return }
        closeTab(activeRoom)
    }

    private func switchOpenedRoom(step: Int) {
        guard openedRooms.count >= 2 else { return }
        guard let currentID = selectedRoomID,
              let currentIndex = openedRooms.firstIndex(where: { $0.id == currentID }) else {
            selectedRoomID = step >= 0 ? openedRooms.first?.id : openedRooms.last?.id
            return
        }
        let nextIndex = (currentIndex + step + openedRooms.count) % openedRooms.count
        selectedRoomID = openedRooms[nextIndex].id
    }

    private func cycleCategory(step: Int) {
        guard !watching, showsChips else { return }
        let list = chips
        guard list.count > 1 else { return }
        let currentIndex = list.firstIndex(where: { $0.id == chip.id }) ?? 0
        let nextIndex = (currentIndex + step + list.count) % list.count
        selectChip(id: list[nextIndex].id)
    }

    // MARK: - Video-Only Fullscreen Lifecycle

    private func toggleVideoFullScreen() {
        if isVideoFullScreen {
            exitVideoFullScreen()
        } else {
            enterVideoFullScreen()
        }
    }

    private func enterVideoFullScreen() {
        guard watching else { return }
        if !isVideoFullScreen {
            savedColumnVisibility = columnVisibility
        }
        isVideoFullScreen = true
        var tx = Transaction()
        tx.disablesAnimations = true
        withTransaction(tx) {
            columnVisibility = .detailOnly
        }
        let window = windowBox.window ?? NSApp.keyWindow
        WindowChromeInstaller.apply(
            to: window,
            appearanceMode: preferences.appearanceMode,
            isVideoFullScreen: true,
            isAlwaysOnTop: isAlwaysOnTop
        )
        if let window, !window.styleMask.contains(.fullScreen) {
            enteredOSFullScreenForVideo = true
            window.toggleFullScreen(nil)
        } else {
            enteredOSFullScreenForVideo = false
        }
    }

    private func exitVideoFullScreen() {
        guard isVideoFullScreen else { return }
        let window = windowBox.window ?? NSApp.keyWindow
        if enteredOSFullScreenForVideo, let window, window.styleMask.contains(.fullScreen) {
            window.toggleFullScreen(nil)
        } else {
            restoreChromeAfterVideoFullScreen()
        }
    }

    private func restoreChromeAfterVideoFullScreen() {
        isVideoFullScreen = false
        enteredOSFullScreenForVideo = false
        columnVisibility = savedColumnVisibility
        let window = windowBox.window ?? NSApp.keyWindow
        WindowChromeInstaller.apply(
            to: window,
            appearanceMode: preferences.appearanceMode,
            isVideoFullScreen: false,
            isAlwaysOnTop: isAlwaysOnTop
        )
    }

    private func handleWindowFullScreenChange(_ entering: Bool) {
        isWindowFullScreen = entering
        if entering && watching && !isVideoFullScreen {
            savedColumnVisibility = columnVisibility
            enteredOSFullScreenForVideo = true
            isVideoFullScreen = true
            columnVisibility = .detailOnly
            WindowChromeInstaller.apply(
                to: windowBox.window ?? NSApp.keyWindow,
                appearanceMode: preferences.appearanceMode,
                isVideoFullScreen: true,
                isAlwaysOnTop: isAlwaysOnTop
            )
        } else if !entering && isVideoFullScreen {
            restoreChromeAfterVideoFullScreen()
        }
    }

    // MARK: - Data Loading

    private func loadAllCategories() async {
        await withTaskGroup(of: (LivePlatform, [LiveCategory]).self) { group in
            for item in LivePlatform.allCases {
                group.addTask {
                    let list = (try? await SiteRegistry.site(for: item).categories()) ?? []
                    return (item, list)
                }
            }
            for await (item, list) in group {
                if !list.isEmpty {
                    categories[item] = list
                }
            }
        }
    }

    private func loadCategories(for item: LivePlatform) async {
        if let list = try? await SiteRegistry.site(for: item).categories(), !list.isEmpty {
            categories[item] = list
        }
    }

    private func cancelLibraryRefresh() {
        libraryRefreshTask?.cancel()
        libraryRefreshTask = nil
        refreshingLibrary = false
    }

    private func reload(clearFirst: Bool) async {
        if searching { return }
        cancelLibraryRefresh()
        errorText = nil
        switch activeSection {
        case .favorites, .history:
            let isFavorites = (activeSection == .favorites)
            let source = isFavorites ? library.favorites : library.history
            let prepared = library.preparedLibraryView(
                from: source,
                sortLiveFirst: isFavorites,
                forceRefresh: !clearFirst,
                maxRefreshCount: isFavorites ? source.count : 30
            )
            rooms = prepared.display
            loading = false
            if !prepared.targetsToRefresh.isEmpty {
                startLibraryStatusRefresh(
                    targets: prepared.targetsToRefresh,
                    targetSection: activeSection
                )
            }
        case .platform, .room:
            if clearFirst {
                rooms = []
            }
            loading = true
            defer { loading = false }
            do {
                rooms = try await loadBrowseRooms()
            } catch {
                rooms = []
                errorText = error.localizedDescription
            }
        }
    }

    private func startLibraryStatusRefresh(targets: [LiveRoom], targetSection: SidebarDestination) {
        refreshingLibrary = true
        libraryRefreshTask = Task { @MainActor in
            var iterator = targets.makeIterator()
            var pendingBatch: [LiveRoom] = []

            await withTaskGroup(of: LiveRoom?.self) { group in
                let maxConcurrent = min(6, targets.count)
                for _ in 0..<maxConcurrent {
                    guard let target = iterator.next() else { break }
                    group.addTask {
                        guard !Task.isCancelled else { return nil }
                        let site = SiteRegistry.site(for: target.platform)
                        guard let fresh = try? await site.detail(for: target) else { return nil }
                        return target.merged(with: fresh)
                    }
                }

                for await refreshed in group {
                    if Task.isCancelled {
                        group.cancelAll()
                        break
                    }
                    if let refreshed {
                        pendingBatch.append(refreshed)
                        if pendingBatch.count >= 4 {
                            flushLibraryBatch(pendingBatch, targetSection: targetSection)
                            pendingBatch.removeAll(keepingCapacity: true)
                        }
                    }
                    if let next = iterator.next() {
                        group.addTask {
                            guard !Task.isCancelled else { return nil }
                            let site = SiteRegistry.site(for: next.platform)
                            guard let fresh = try? await site.detail(for: next) else { return nil }
                            return next.merged(with: fresh)
                        }
                    }
                }
            }

            if !pendingBatch.isEmpty {
                flushLibraryBatch(pendingBatch, targetSection: targetSection)
            }
            if !Task.isCancelled {
                refreshingLibrary = false
                libraryRefreshTask = nil
            }
        }
    }

    @MainActor
    private func flushLibraryBatch(_ batch: [LiveRoom], targetSection: SidebarDestination) {
        guard !batch.isEmpty else { return }
        library.applyRefreshedDetails(batch)
        guard !Task.isCancelled, activeSection == targetSection, !searching else { return }
        let isFavorites = (targetSection == .favorites)
        let source = isFavorites ? library.favorites : library.history
        rooms = library.preparedLibraryView(
            from: source,
            sortLiveFirst: isFavorites,
            forceRefresh: false,
            maxRefreshCount: 0
        ).display
    }

    private func loadBrowseRooms() async throws -> [LiveRoom] {
        let site = SiteRegistry.site(for: platform)
        switch chip {
        case .recommend:
            return (try await site.recommend(page: 1)).filter(\.isLive)
        case .category(let category):
            if let selectedArea {
                return (try await site.rooms(in: selectedArea, page: 1)).filter(\.isLive)
            }
            var areas = category.children
            if areas.isEmpty, platform == .douyu {
                let fetched = await SiteRegistry.douyu.fetchSubCategories(for: category)
                if !fetched.isEmpty {
                    areas = fetched
                    if var list = categories[.douyu],
                       let idx = list.firstIndex(where: { $0.id == category.id }) {
                        list[idx].children = fetched
                        categories[.douyu] = list
                        chip = .category(list[idx])
                    }
                }
            }
            if let allArea = areas.first(where: { $0.areaId == "0" || (platform == .douyin && $0.areaId == category.id) }) {
                return (try await site.rooms(in: allArea, page: 1)).filter(\.isLive)
            }
            if areas.isEmpty {
                return (try await site.recommend(page: 1)).filter(\.isLive)
            }
            let targetAreas = Array(areas.prefix(4))
            let batches = await withTaskGroup(of: (Int, [LiveRoom]).self) { group in
                for (index, area) in targetAreas.enumerated() {
                    group.addTask {
                        let items = (try? await site.rooms(in: area, page: 1)) ?? []
                        return (index, items)
                    }
                }
                var collected: [(Int, [LiveRoom])] = []
                for await pair in group {
                    collected.append(pair)
                }
                return collected.sorted { $0.0 < $1.0 }.map(\.1)
            }
            var merged: [LiveRoom] = []
            var seen = Set<String>()
            for batch in batches {
                for room in batch where room.isLive && seen.insert(room.id).inserted {
                    merged.append(room)
                }
                if merged.count >= 36 { break }
            }
            if merged.isEmpty, let first = areas.first {
                return (try await site.rooms(in: first, page: 1)).filter(\.isLive)
            }
            return merged
        }
    }

    private func search() async {
        cancelLibraryRefresh()
        let keyword = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        selectedRoomID = nil
        guard !keyword.isEmpty else {
            searching = false
            await reload(clearFirst: true)
            return
        }
        searching = true
        rooms = []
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
        rooms = results.filter(\.isLive) + results.filter { !$0.isLive }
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

private struct OpenRoomSidebarRow: View {
    let room: LiveRoom
    let isCurrent: Bool
    let isPiP: Bool
    let onClose: () -> Void

    @State private var hovering = false

    var body: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(isCurrent ? AppleTheme.liveRed : (isPiP ? AppleTheme.accentBlue : Color.secondary.opacity(0.35)))
                .frame(width: 6, height: 6)

            Text(room.nick.isEmpty ? room.title : room.nick)
                .font(.system(size: 12.5, weight: isCurrent ? .medium : .regular))
                .lineLimit(1)

            Spacer(minLength: 4)

            if hovering || isCurrent {
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 16, height: 16)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("关闭")
            }
        }
        .padding(.vertical, 1)
        .background(
            BoundaryHoverView(isEnabled: true) { entered in
                if hovering != entered {
                    hovering = entered
                }
            }
        )
    }
}

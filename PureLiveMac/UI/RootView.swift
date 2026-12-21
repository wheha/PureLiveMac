import SwiftUI

enum SidebarItem: Hashable {
    case recommend(LivePlatform)
    case favorites
    case history
    case area(LiveArea)
}

struct RootView: View {
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var accounts: AccountStore
    @State private var selection: SidebarItem = .recommend(.bilibili)
    @State private var categories: [LivePlatform: [LiveCategory]] = [:]
    @State private var rooms: [LiveRoom] = []
    @State private var searchText = ""
    @State private var loading = false
    @State private var errorText: String?
    @State private var openedRoom: LiveRoom?
    @State private var showAccounts = false

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                Section("关注") {
                    Label("我的关注", systemImage: "star").tag(SidebarItem.favorites)
                    Label("观看历史", systemImage: "clock").tag(SidebarItem.history)
                }
                Section("账号") {
                    Button {
                        showAccounts = true
                    } label: {
                        Label(accountSummary, systemImage: "person.crop.circle")
                    }
                    .buttonStyle(.plain)
                }
                ForEach(LivePlatform.allCases) { platform in
                    Section(platform.title) {
                        Label("推荐", systemImage: "flame").tag(SidebarItem.recommend(platform))
                        ForEach(categories[platform] ?? []) { category in
                            DisclosureGroup(category.name) {
                                ForEach(category.children) { area in
                                    Text(area.areaName).tag(SidebarItem.area(area))
                                }
                            }
                        }
                    }
                }
            }
            .navigationSplitViewColumnWidth(min: 200, ideal: 230)
        } detail: {
            VStack(spacing: 0) {
                HStack {
                    TextField("搜索直播间", text: $searchText)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { Task { await search() } }
                    Button("搜索") { Task { await search() } }
                    Button("账号") { showAccounts = true }
                }
                .padding(12)
                if loading {
                    ProgressView("正在加载")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let errorText {
                    Text(errorText)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 14)], spacing: 14) {
                            ForEach(rooms) { room in
                                RoomCard(room: room, favorite: library.isFavorite(room)) {
                                    openedRoom = room
                                } onFavorite: {
                                    library.toggleFavorite(room)
                                }
                            }
                        }
                        .padding(16)
                    }
                }
            }
            .navigationTitle(title)
        }
        .sheet(item: $openedRoom) { room in
            PlayerPage(room: room)
                .environmentObject(library)
                .environmentObject(accounts)
                .frame(minWidth: 960, minHeight: 620)
        }
        .sheet(isPresented: $showAccounts) {
            AccountSheet()
                .environmentObject(accounts)
        }
        .task(id: selection) {
            await loadCategoriesIfNeeded()
            await reload()
        }
    }

    private var accountSummary: String {
        let loggedIn = LivePlatform.allCases.filter { accounts.isLoggedIn($0) }.count
        return loggedIn == 0 ? "登录账号" : "已登录 \(loggedIn) 个平台"
    }

    private var title: String {
        switch selection {
        case .recommend(let platform): return "\(platform.title)推荐"
        case .favorites: return "我的关注"
        case .history: return "观看历史"
        case .area(let area): return area.areaName
        }
    }

    private func loadCategoriesIfNeeded() async {
        let platform: LivePlatform?
        switch selection {
        case .recommend(let value): platform = value
        case .area(let area): platform = area.platform
        case .favorites, .history: platform = nil
        }
        guard let platform, categories[platform] == nil else { return }
        categories[platform] = (try? await SiteRegistry.site(for: platform).categories()) ?? []
    }

    private func reload() async {
        loading = true
        errorText = nil
        defer { loading = false }
        do {
            switch selection {
            case .recommend(let platform):
                rooms = try await SiteRegistry.site(for: platform).recommend(page: 1)
            case .favorites:
                rooms = library.favorites
            case .history:
                rooms = library.history
            case .area(let area):
                rooms = try await SiteRegistry.site(for: area.platform).rooms(in: area, page: 1)
            }
        } catch {
            rooms = []
            errorText = error.localizedDescription
        }
    }

    private func search() async {
        let keyword = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else {
            await reload()
            return
        }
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
        if found.isEmpty { errorText = "没有搜到直播间" }
    }
}

struct RoomCard: View {
    let room: LiveRoom
    let favorite: Bool
    let onOpen: () -> Void
    let onFavorite: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button(action: onOpen) {
                AsyncImage(url: URL(string: room.cover)) { image in
                    image.resizable().scaledToFill()
                } placeholder: {
                    Color.gray.opacity(0.2)
                }
                .frame(height: 124)
                .clipped()
            }
            .buttonStyle(.plain)
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(room.title).font(.headline).lineLimit(2)
                    Text("\(room.nick) · \(room.platform.title)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(room.watching.isEmpty ? room.area : "热度 \(room.watching)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button(action: onFavorite) {
                    Image(systemName: favorite ? "star.fill" : "star")
                }
                .buttonStyle(.plain)
            }
        }
        .padding(8)
        .background(.background)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(.quaternary))
    }
}

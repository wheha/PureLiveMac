import Foundation
import Combine

@MainActor
final class LibraryStore: ObservableObject {
    @Published private(set) var favorites: [LiveRoom] = []
    @Published private(set) var history: [LiveRoom] = []

    static let statusFreshTTL: TimeInterval = 45

    private let defaults: UserDefaults
    private let favoritesKey = "purelive.favorites"
    private let historyKey = "purelive.history"
    private var lastCheckedAt: [String: Date] = [:]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        favorites = load(favoritesKey)
        history = load(historyKey)
    }

    func isFavorite(_ room: LiveRoom) -> Bool {
        favorites.contains { $0.id == room.id }
    }

    func isStatusFresh(_ roomID: String, now: Date = Date()) -> Bool {
        guard let ts = lastCheckedAt[roomID] else { return false }
        return now.timeIntervalSince(ts) < Self.statusFreshTTL
    }

    func hasCheckedInSession(_ roomID: String) -> Bool {
        lastCheckedAt[roomID] != nil
    }

    func toggleFavorite(_ room: LiveRoom) {
        if let index = favorites.firstIndex(where: { $0.id == room.id }) {
            favorites.remove(at: index)
        } else {
            favorites.insert(room, at: 0)
        }
        save(favorites, key: favoritesKey)
    }

    func remember(_ room: LiveRoom) {
        let existing = history.first(where: { $0.id == room.id })
            ?? favorites.first(where: { $0.id == room.id })
        let entry = existing.map { $0.merged(with: room) } ?? room
        if history.first == entry {
            return
        }
        history.removeAll { $0.id == room.id }
        history.insert(entry, at: 0)
        if history.count > 80 { history = Array(history.prefix(80)) }
        save(history, key: historyKey)
    }

    func updateDetail(_ fresh: LiveRoom, now: Date = Date()) {
        applyRefreshedDetails([fresh], now: now)
    }

    func applyRefreshedDetails(_ refreshed: [LiveRoom], now: Date = Date()) {
        guard !refreshed.isEmpty else { return }
        var map: [String: LiveRoom] = [:]
        for room in refreshed {
            map[room.id] = room
            if room.status != .unknown {
                lastCheckedAt[room.id] = now
            }
        }

        var nextFavorites = favorites
        var favoritesChanged = false
        for index in nextFavorites.indices {
            let existing = nextFavorites[index]
            if let fresh = map[existing.id] {
                let merged = existing.merged(with: fresh)
                if merged != existing {
                    nextFavorites[index] = merged
                    favoritesChanged = true
                }
            }
        }
        if favoritesChanged {
            favorites = nextFavorites
            save(favorites, key: favoritesKey)
        }

        var nextHistory = history
        var historyChanged = false
        for index in nextHistory.indices {
            let existing = nextHistory[index]
            if let fresh = map[existing.id] {
                let merged = existing.merged(with: fresh)
                if merged != existing {
                    nextHistory[index] = merged
                    historyChanged = true
                }
            }
        }
        if historyChanged {
            history = nextHistory
            save(history, key: historyKey)
        }
    }

    func preparedLibraryView(
        from source: [LiveRoom],
        sortLiveFirst: Bool,
        forceRefresh: Bool,
        maxRefreshCount: Int,
        pendingIDs: Set<String>? = nil,
        now: Date = Date()
    ) -> (display: [LiveRoom], targetsToRefresh: [LiveRoom]) {
        let targetsToRefresh: [LiveRoom]
        if pendingIDs == nil {
            let slice = source.prefix(max(0, maxRefreshCount))
            targetsToRefresh = slice.filter { forceRefresh || !isStatusFresh($0.id, now: now) }
        } else {
            targetsToRefresh = []
        }

        let displayRaw = source.map { room -> LiveRoom in
            guard !hasCheckedInSession(room.id) else { return room }
            var copy = room
            copy.status = .unknown
            return copy
        }

        if sortLiveFirst {
            let sorted = displayRaw.enumerated().sorted { lhs, rhs in
                let leftRank = statusSortBucket(lhs.element.status)
                let rightRank = statusSortBucket(rhs.element.status)
                if leftRank != rightRank { return leftRank < rightRank }
                return lhs.offset < rhs.offset
            }.map(\.element)
            return (sorted, targetsToRefresh)
        }
        return (displayRaw, targetsToRefresh)
    }

    private func statusSortBucket(_ status: LiveStatus) -> Int {
        switch status {
        case .live: return 0
        case .unknown: return 1
        case .offline, .carousel: return 2
        }
    }

    private func load(_ key: String) -> [LiveRoom] {
        guard let data = defaults.data(forKey: key) else { return [] }
        let rooms = (try? JSONDecoder().decode([LiveRoom].self, from: data)) ?? []
        return rooms.map { room in
            var copy = room
            copy.title = JSONBox.decodeHTML(room.title)
            copy.nick = JSONBox.decodeHTML(room.nick)
            if copy.watching.contains("看过") {
                copy.watching = ""
            }
            return copy
        }
    }

    private func save(_ rooms: [LiveRoom], key: String) {
        if let data = try? JSONEncoder().encode(rooms) {
            defaults.set(data, forKey: key)
        }
    }
}

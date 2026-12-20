import Foundation
import Combine

@MainActor
final class LibraryStore: ObservableObject {
    @Published private(set) var favorites: [LiveRoom] = []
    @Published private(set) var history: [LiveRoom] = []

    private let favoritesKey = "purelive.favorites"
    private let historyKey = "purelive.history"

    init() {
        favorites = load(favoritesKey)
        history = load(historyKey)
    }

    func isFavorite(_ room: LiveRoom) -> Bool {
        favorites.contains { $0.id == room.id }
    }

    func toggleFavorite(_ room: LiveRoom) {
        if let index = favorites.firstIndex(where: { $0.id == room.id }) {
            favorites.remove(at: index)
        } else {
            favorites.insert(room, at: 0)
        }
        save(favorites, key: favoritesKey)
    }

    func refreshFavorite(_ room: LiveRoom) {
        guard let index = favorites.firstIndex(where: { $0.id == room.id }) else { return }
        favorites[index] = room
        save(favorites, key: favoritesKey)
    }

    func remember(_ room: LiveRoom) {
        history.removeAll { $0.id == room.id }
        history.insert(room, at: 0)
        if history.count > 80 { history = Array(history.prefix(80)) }
        save(history, key: historyKey)
    }

    private func load(_ key: String) -> [LiveRoom] {
        guard let data = UserDefaults.standard.data(forKey: key) else { return [] }
        let rooms = (try? JSONDecoder().decode([LiveRoom].self, from: data)) ?? []
        return rooms.map { room in
            var copy = room
            copy.title = JSONBox.decodeHTML(room.title)
            copy.nick = JSONBox.decodeHTML(room.nick)
            return copy
        }
    }

    private func save(_ rooms: [LiveRoom], key: String) {
        if let data = try? JSONEncoder().encode(rooms) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }
}

import SwiftUI

@main
struct PureLiveMacApp: App {
    @StateObject private var library = LibraryStore()
    @StateObject private var accounts = AccountStore.shared

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(library)
                .environmentObject(accounts)
                .frame(minWidth: 980, minHeight: 640)
        }
        .defaultSize(width: 1180, height: 760)
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandMenu("播放") {
                Button("暂停或继续") {
                    NotificationCenter.default.post(name: .pureLiveTogglePause, object: nil)
                }
                Button("全屏") {
                    NotificationCenter.default.post(name: .pureLiveToggleFullScreen, object: nil)
                }
                .keyboardShortcut("f", modifiers: [.command, .control])
            }
        }

        WindowGroup(id: "player", for: LiveRoom.self) { $room in
            if let room {
                PlayerPage(room: room)
                    .environmentObject(library)
                    .environmentObject(accounts)
            }
        }
        .defaultSize(width: 1080, height: 680)
        .windowStyle(.hiddenTitleBar)

        Settings {
            AccountSettingsView()
                .environmentObject(accounts)
        }
    }
}

extension Notification.Name {
    static let pureLiveTogglePause = Notification.Name("pureLiveTogglePause")
    static let pureLiveToggleFullScreen = Notification.Name("pureLiveToggleFullScreen")
    static let pureLiveRefresh = Notification.Name("pureLiveRefresh")
}

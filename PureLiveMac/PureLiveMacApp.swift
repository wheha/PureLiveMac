import SwiftUI

@main
struct PureLiveMacApp: App {
    @StateObject private var library = LibraryStore()
    @StateObject private var accounts = AccountStore.shared
    @StateObject private var preferences = AppPreferences.shared

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(library)
                .environmentObject(accounts)
                .environmentObject(preferences)
                .frame(minWidth: 960, minHeight: 640)
        }
        .windowStyle(.automatic)
        .windowToolbarStyle(.unified(showsTitle: false))
        .defaultSize(width: 1280, height: 820)
        .commands {
            CommandGroup(replacing: .newItem) {}
        }

        Settings {
            SettingsSheet()
                .environmentObject(preferences)
        }
    }
}

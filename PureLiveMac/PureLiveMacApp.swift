import SwiftUI

@main
struct PureLiveMacApp: App {
    @StateObject private var library = LibraryStore()
    @StateObject private var accounts = AccountStore.shared
    @StateObject private var preferences = AppPreferences.shared
    @StateObject private var commandCenter = AppCommandCenter()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(library)
                .environmentObject(accounts)
                .environmentObject(preferences)
                .environmentObject(commandCenter)
                .frame(minWidth: 960, minHeight: 640)
        }
        .windowStyle(.automatic)
        .windowToolbarStyle(.unified(showsTitle: false))
        .defaultSize(width: 1280, height: 820)
        .commands {
            PureLiveCommands(center: commandCenter)
        }
    }
}

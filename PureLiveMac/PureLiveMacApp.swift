import AppKit
import SwiftUI

@main
struct PureLiveMacApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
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

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var appearanceObservation: NSKeyValueObservation?
    private var currentIsDark: Bool?

    func applicationDidFinishLaunching(_ notification: Notification) {
        updateAppIcon(for: NSApp.effectiveAppearance)
        appearanceObservation = NSApp.observe(\.effectiveAppearance, options: [.new]) { [weak self] app, _ in
            Task { @MainActor in
                self?.updateAppIcon(for: app.effectiveAppearance)
            }
        }
    }

    @MainActor
    private func updateAppIcon(for appearance: NSAppearance) {
        let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        guard isDark != currentIsDark else { return }
        let assetName = isDark ? "AppIconDark" : "AppIconLight"
        if let icon = NSImage(named: assetName) {
            NSApp.applicationIconImage = icon
            currentIsDark = isDark
        }
    }
}

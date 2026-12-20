import AppKit
import SwiftUI

enum ScreenshotDemo {
    static var enabled: Bool {
        ProcessInfo.processInfo.environment["PURELIVE_SCREENSHOT_DEMO"] == "1"
    }

    static var outputDirectory: URL {
        if let raw = ProcessInfo.processInfo.environment["PURELIVE_SCREENSHOT_DIR"], !raw.isEmpty {
            return URL(fileURLWithPath: raw, isDirectory: true)
        }
        return FileManager.default.temporaryDirectory.appendingPathComponent("chrome-ui-real", isDirectory: true)
    }

    @MainActor
    static func capture(named name: String) {
        guard let window = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil }) else { return }
        window.displayIfNeeded()
        let view = window.contentView?.superview ?? window.contentView
        guard let view else { return }
        let bounds = view.bounds
        guard let rep = view.bitmapImageRepForCachingDisplay(in: bounds) else { return }
        view.cacheDisplay(in: bounds, to: rep)
        guard let data = rep.representation(using: .png, properties: [:]) else { return }
        for directory in destinations() {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try? data.write(to: directory.appendingPathComponent(name))
        }
    }

    private static func destinations() -> [URL] {
        var urls = [FileManager.default.temporaryDirectory.appendingPathComponent("chrome-ui-real", isDirectory: true)]
        if let raw = ProcessInfo.processInfo.environment["PURELIVE_SCREENSHOT_DIR"], !raw.isEmpty {
            urls.append(URL(fileURLWithPath: raw, isDirectory: true))
        }
        return urls
    }
}

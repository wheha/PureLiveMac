import AppKit
import SwiftUI

enum ScreenshotDemo {
    static var enabled: Bool {
        ProcessInfo.processInfo.environment["PURELIVE_SCREENSHOT_DEMO"] == "1"
    }

    @MainActor
    static func capture(named name: String) {
        let window = NSApp.keyWindow
            ?? NSApp.windows.last(where: { $0.isVisible && $0.contentView != nil })
        guard let window else { return }
        window.displayIfNeeded()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)

        for directory in destinations() {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let url = directory.appendingPathComponent(name)
            if captureWithScreenCapture(window: window, to: url) { continue }
            captureWithViewCache(window: window, to: url)
        }
    }

    private static func destinations() -> [URL] {
        var urls = [FileManager.default.temporaryDirectory.appendingPathComponent("white-ui-real", isDirectory: true)]
        if let raw = ProcessInfo.processInfo.environment["PURELIVE_SCREENSHOT_DIR"], !raw.isEmpty {
            urls.append(URL(fileURLWithPath: raw, isDirectory: true))
        }
        return urls
    }

    private static func captureWithScreenCapture(window: NSWindow, to url: URL) -> Bool {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        task.arguments = ["-x", "-l", String(window.windowNumber), url.path]
        do {
            try task.run()
            task.waitUntilExit()
        } catch {
            return false
        }
        guard task.terminationStatus == 0,
              let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? NSNumber,
              size.intValue > 20_000 else {
            return false
        }
        return true
    }

    private static func captureWithViewCache(window: NSWindow, to url: URL) {
        let view = window.contentView?.superview ?? window.contentView
        guard let view else { return }
        let bounds = view.bounds
        guard let rep = view.bitmapImageRepForCachingDisplay(in: bounds) else { return }
        view.cacheDisplay(in: bounds, to: rep)
        guard let data = rep.representation(using: .png, properties: [:]) else { return }
        try? data.write(to: url)
    }
}

import AppKit
import XCTest
@testable import PureLiveMac

@MainActor
final class ShortcutTests: XCTestCase {
    func testShortcutResolverHandlesPlayerSingleKeysAndShiftVolumeFineTune() {
        let ctx = ShortcutKeyContext(isWatching: true, isFullScreen: false, openedRoomCount: 2)

        XCTAssertEqual(
            ShortcutResolver.resolve(ShortcutKeyStroke(keyCode: 49, characters: " ", modifiers: []), context: ctx),
            .playerTogglePause
        )
        XCTAssertEqual(
            ShortcutResolver.resolve(ShortcutKeyStroke(keyCode: 53, characters: "", modifiers: []), context: ctx),
            .playerEscape
        )
        XCTAssertEqual(
            ShortcutResolver.resolve(ShortcutKeyStroke(keyCode: 126, characters: "", modifiers: [.numericPad, .function]), context: ctx),
            .playerVolumeDelta(0.10)
        )
        XCTAssertEqual(
            ShortcutResolver.resolve(ShortcutKeyStroke(keyCode: 126, characters: "", modifiers: [.shift, .numericPad, .function]), context: ctx),
            .playerVolumeDelta(0.02)
        )
        XCTAssertEqual(
            ShortcutResolver.resolve(ShortcutKeyStroke(keyCode: 125, characters: "", modifiers: [.numericPad, .function]), context: ctx),
            .playerVolumeDelta(-0.10)
        )
        XCTAssertEqual(
            ShortcutResolver.resolve(ShortcutKeyStroke(keyCode: 125, characters: "", modifiers: [.shift, .numericPad, .function]), context: ctx),
            .playerVolumeDelta(-0.02)
        )

        let letters: [(String, ResolvedShortcutAction)] = [
            ("m", .playerToggleMute),
            ("f", .playerToggleFullScreen),
            ("p", .playerTogglePiP),
            ("r", .playerReload),
            ("l", .playerJumpToLiveEdge),
            ("q", .playerCycleQuality),
            ("n", .playerNextLine),
            ("a", .playerToggleAspectFill),
            ("s", .playerToggleFavorite),
            ("t", .toggleAlwaysOnTop),
            ("i", .playerToggleStats),
        ]
        for (char, expected) in letters {
            XCTAssertEqual(
                ShortcutResolver.resolve(ShortcutKeyStroke(keyCode: 0, characters: char, modifiers: []), context: ctx),
                expected,
                "Expected key '\(char)' to map to \(expected)"
            )
        }

        // 't' pin-on-top is disabled while in video fullscreen.
        let fsCtx = ShortcutKeyContext(isWatching: true, isFullScreen: true)
        XCTAssertNil(
            ShortcutResolver.resolve(ShortcutKeyStroke(keyCode: 0, characters: "t", modifiers: []), context: fsCtx)
        )
    }

    func testShortcutResolverIgnoresSingleKeysWhileTypingOrSheetOpen() {
        let typingWatching = ShortcutKeyContext(isWatching: true, isTextInputFocused: true)
        XCTAssertNil(ShortcutResolver.resolve(ShortcutKeyStroke(keyCode: 49, characters: " ", modifiers: []), context: typingWatching))
        XCTAssertNil(ShortcutResolver.resolve(ShortcutKeyStroke(keyCode: 0, characters: "q", modifiers: []), context: typingWatching))

        let sheetOpen = ShortcutKeyContext(isWatching: true, openedRoomCount: 3, hasAttachedSheet: true)
        XCTAssertNil(ShortcutResolver.resolve(ShortcutKeyStroke(keyCode: 0, characters: "m", modifiers: []), context: sheetOpen))
        XCTAssertNil(ShortcutResolver.resolve(ShortcutKeyStroke(keyCode: 0, characters: "w", modifiers: .command), context: sheetOpen))
        XCTAssertNil(ShortcutResolver.resolve(ShortcutKeyStroke(keyCode: 48, characters: "\t", modifiers: .control), context: sheetOpen))

        // While typing in browse search field, only Escape clears/exits an active search.
        let typingBrowseSearching = ShortcutKeyContext(isWatching: false, showsChips: true, isSearching: true, isTextInputFocused: true)
        XCTAssertNil(ShortcutResolver.resolve(ShortcutKeyStroke(keyCode: 0, characters: "/", modifiers: []), context: typingBrowseSearching))
        XCTAssertNil(ShortcutResolver.resolve(ShortcutKeyStroke(keyCode: 0, characters: "[", modifiers: []), context: typingBrowseSearching))
        XCTAssertEqual(
            ShortcutResolver.resolve(ShortcutKeyStroke(keyCode: 53, characters: "", modifiers: []), context: typingBrowseSearching),
            .exitSearch
        )
        let typingBrowseIdle = ShortcutKeyContext(isWatching: false, showsChips: true, isSearching: false, isTextInputFocused: true)
        XCTAssertNil(ShortcutResolver.resolve(ShortcutKeyStroke(keyCode: 53, characters: "", modifiers: []), context: typingBrowseIdle))
    }

    func testShortcutResolverHandlesBrowseAndTabShortcutsAndPreservesSystemHide() {
        let browseCtx = ShortcutKeyContext(isWatching: false, showsChips: true, isSearching: false, openedRoomCount: 2)
        XCTAssertEqual(
            ShortcutResolver.resolve(ShortcutKeyStroke(keyCode: 0, characters: "/", modifiers: []), context: browseCtx),
            .focusSearch
        )
        XCTAssertNil(
            ShortcutResolver.resolve(ShortcutKeyStroke(keyCode: 0, characters: "/", modifiers: .shift), context: browseCtx)
        )
        XCTAssertEqual(
            ShortcutResolver.resolve(ShortcutKeyStroke(keyCode: 0, characters: "[", modifiers: []), context: browseCtx),
            .previousCategory
        )
        XCTAssertEqual(
            ShortcutResolver.resolve(ShortcutKeyStroke(keyCode: 0, characters: "]", modifiers: []), context: browseCtx),
            .nextCategory
        )
        // ⌘W passes through when not watching so macOS closes the window normally.
        XCTAssertNil(
            ShortcutResolver.resolve(ShortcutKeyStroke(keyCode: 0, characters: "w", modifiers: .command), context: browseCtx)
        )
        // Secondary aliases for Favorites (⌘5) and History (⌘6).
        XCTAssertEqual(
            ShortcutResolver.resolve(ShortcutKeyStroke(keyCode: 0, characters: "5", modifiers: .command), context: browseCtx),
            .selectFavorites
        )
        XCTAssertEqual(
            ShortcutResolver.resolve(ShortcutKeyStroke(keyCode: 0, characters: "6", modifiers: .command), context: browseCtx),
            .selectHistory
        )
        // Tab cycling between opened rooms.
        XCTAssertEqual(
            ShortcutResolver.resolve(ShortcutKeyStroke(keyCode: 48, characters: "\t", modifiers: .control), context: browseCtx),
            .nextOpenedRoom
        )
        XCTAssertEqual(
            ShortcutResolver.resolve(ShortcutKeyStroke(keyCode: 48, characters: "\t", modifiers: [.control, .shift]), context: browseCtx),
            .previousOpenedRoom
        )
        // Disabled when fewer than 2 rooms are open.
        let oneRoom = ShortcutKeyContext(isWatching: true, openedRoomCount: 1)
        XCTAssertNil(
            ShortcutResolver.resolve(ShortcutKeyStroke(keyCode: 48, characters: "\t", modifiers: .control), context: oneRoom)
        )
        // ⌘W closes active room when watching.
        XCTAssertEqual(
            ShortcutResolver.resolve(ShortcutKeyStroke(keyCode: 0, characters: "w", modifiers: .command), context: oneRoom),
            .closeActiveRoom
        )
        // Never intercept macOS ⌘H (Hide App) or ⌃⌘F (system Full Screen).
        XCTAssertNil(
            ShortcutResolver.resolve(ShortcutKeyStroke(keyCode: 0, characters: "h", modifiers: .command), context: oneRoom)
        )
        XCTAssertNil(
            ShortcutResolver.resolve(ShortcutKeyStroke(keyCode: 0, characters: "f", modifiers: [.command, .control]), context: oneRoom)
        )
    }

    func testWindowChromeAppliesFloatingLevelOnlyOutsideVideoFullScreen() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 480),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )

        WindowChromeInstaller.apply(to: window, appearanceMode: .system, isVideoFullScreen: false, isAlwaysOnTop: false)
        XCTAssertEqual(window.level, .normal)

        WindowChromeInstaller.apply(to: window, appearanceMode: .system, isVideoFullScreen: false, isAlwaysOnTop: true)
        XCTAssertEqual(window.level, .floating)

        WindowChromeInstaller.apply(to: window, appearanceMode: .system, isVideoFullScreen: true, isAlwaysOnTop: true)
        XCTAssertEqual(window.level, .normal)

        WindowChromeInstaller.apply(to: window, appearanceMode: .system, isVideoFullScreen: false, isAlwaysOnTop: true)
        XCTAssertEqual(window.level, .floating)
    }
}

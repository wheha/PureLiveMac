import AppKit
import Combine
import SwiftUI

struct ShortcutKeyContext: Equatable {
    var isWatching: Bool = false
    var isFullScreen: Bool = false
    var showsChips: Bool = false
    var isSearching: Bool = false
    var openedRoomCount: Int = 0
    var isTextInputFocused: Bool = false
    var hasAttachedSheet: Bool = false
}

struct ShortcutKeyStroke {
    var keyCode: UInt16
    var characters: String
    var modifiers: NSEvent.ModifierFlags
}

enum ResolvedShortcutAction: Equatable {
    // Player single keys
    case playerTogglePause
    case playerEscape
    case playerVolumeDelta(Float)
    case playerToggleMute
    case playerToggleFullScreen
    case playerTogglePiP
    case playerReload
    case playerJumpToLiveEdge
    case playerCycleQuality
    case playerNextLine
    case playerToggleAspectFill
    case playerToggleFavorite
    case toggleAlwaysOnTop
    case playerToggleStats

    // Browse keys
    case focusSearch
    case previousCategory
    case nextCategory
    case exitSearch

    // Window-scoped modifier shortcuts
    case closeActiveRoom
    case nextOpenedRoom
    case previousOpenedRoom
    case selectFavorites
    case selectHistory
}

enum ShortcutResolver {
    private static let relevantModifiers: NSEvent.ModifierFlags = [.command, .control, .option, .shift]
    private static let commandControlOption: NSEvent.ModifierFlags = [.command, .control, .option]

    static func resolve(_ stroke: ShortcutKeyStroke, context: ShortcutKeyContext) -> ResolvedShortcutAction? {
        if context.hasAttachedSheet {
            return nil
        }

        let mods = stroke.modifiers.intersection(relevantModifiers)
        let chars = stroke.characters.lowercased()

        // Allow Escape to clear/exit search while the search field has focus.
        if !context.isWatching && context.isTextInputFocused {
            if stroke.keyCode == 53 && mods.isEmpty && context.isSearching {
                return .exitSearch
            }
            return nil
        }

        // Window-scoped modifier shortcuts (preserve macOS ⌘H Hide App and ⌃⌘F Full Screen).
        if mods == .command {
            switch chars {
            case "w":
                return context.isWatching ? .closeActiveRoom : nil
            case "5":
                return .selectFavorites
            case "6":
                return .selectHistory
            default:
                break
            }
        }

        if stroke.keyCode == 48 && context.openedRoomCount >= 2 { // Tab
            if mods == .control {
                return .nextOpenedRoom
            }
            if mods == [.control, .shift] {
                return .previousOpenedRoom
            }
        }

        // Single-key shortcuts never fire when ⌘ / ⌃ / ⌥ is held or during text input.
        guard !context.isTextInputFocused, mods.intersection(commandControlOption).isEmpty else {
            return nil
        }

        if context.isWatching {
            let isShift = mods.contains(.shift)
            switch stroke.keyCode {
            case 49: // Space
                return .playerTogglePause
            case 53: // Escape
                return .playerEscape
            case 126: // Up arrow
                return .playerVolumeDelta(isShift ? 0.02 : 0.10)
            case 125: // Down arrow
                return .playerVolumeDelta(isShift ? -0.02 : -0.10)
            default:
                break
            }

            switch chars {
            case "m": return .playerToggleMute
            case "f": return .playerToggleFullScreen
            case "p": return .playerTogglePiP
            case "r": return .playerReload
            case "l": return .playerJumpToLiveEdge
            case "q": return .playerCycleQuality
            case "n": return .playerNextLine
            case "a": return .playerToggleAspectFill
            case "s": return .playerToggleFavorite
            case "t": return context.isFullScreen ? nil : .toggleAlwaysOnTop
            case "i": return .playerToggleStats
            default: return nil
            }
        } else {
            if stroke.keyCode == 53 && context.isSearching {
                return .exitSearch
            }
            if mods.contains(.shift) {
                return nil
            }
            switch chars {
            case "/":
                return .focusSearch
            case "[":
                return context.showsChips ? .previousCategory : nil
            case "]":
                return context.showsChips ? .nextCategory : nil
            default:
                return nil
            }
        }
    }
}

@MainActor
final class AppCommandCenter: ObservableObject {
    // Menu state
    @Published var isWatching = false
    @Published var isVideoFullScreen = false
    @Published var isAlwaysOnTop = false
    @Published var canToggleSidebar = true
    @Published var canCycleCategories = false
    @Published var openedRoomCount = 0
    @Published var canPiP = false
    @Published var isPiPActive = false
    @Published var isPaused = false
    @Published var isMuted = false
    @Published var isAspectFill = false
    @Published var isCurrentRoomFavorite = false
    @Published var isStatsHUDVisible = false
    @Published var hasMultipleQualities = false
    @Published var hasMultipleLines = false

    // Root navigation callbacks
    var onSelectPlatform: ((LivePlatform) -> Void)?
    var onSelectFavorites: (() -> Void)?
    var onSelectHistory: (() -> Void)?
    var onFocusSearch: (() -> Void)?
    var onRefresh: (() -> Void)?
    var onReturnToBrowse: (() -> Void)?
    var onCloseActiveRoom: (() -> Void)?
    var onPreviousOpenedRoom: (() -> Void)?
    var onNextOpenedRoom: (() -> Void)?
    var onPreviousCategory: (() -> Void)?
    var onNextCategory: (() -> Void)?
    var onExitSearch: (() -> Void)?
    var onToggleSidebar: (() -> Void)?
    var onToggleAlwaysOnTop: (() -> Void)?
    var onOpenSettings: (() -> Void)?
    var onOpenAccounts: (() -> Void)?
    var onToggleShortcutsHelp: (() -> Void)?

    // Active player callbacks (owned by the active PlayerPage instance)
    private var playerOwnerID: UUID?
    var onPlayerTogglePause: (() -> Void)?
    var onPlayerToggleMute: (() -> Void)?
    var onPlayerVolumeDelta: ((Float) -> Void)?
    var onPlayerJumpToLiveEdge: (() -> Void)?
    var onPlayerCycleQuality: (() -> Void)?
    var onPlayerNextLine: (() -> Void)?
    var onPlayerToggleAspectFill: (() -> Void)?
    var onPlayerTogglePiP: (() -> Void)?
    var onPlayerToggleFavorite: (() -> Void)?
    var onPlayerToggleStats: (() -> Void)?
    var onPlayerToggleFullScreen: (() -> Void)?
    var onPlayerEscape: (() -> Void)?
    var onPlayerReload: (() -> Void)?
    var onPlayerOSD: ((String, String) -> Void)?

    func claimPlayerOwner(_ id: UUID) {
        playerOwnerID = id
    }

    func releasePlayerOwner(_ id: UUID) {
        guard playerOwnerID == id else { return }
        playerOwnerID = nil
        onPlayerTogglePause = nil
        onPlayerToggleMute = nil
        onPlayerVolumeDelta = nil
        onPlayerJumpToLiveEdge = nil
        onPlayerCycleQuality = nil
        onPlayerNextLine = nil
        onPlayerToggleAspectFill = nil
        onPlayerTogglePiP = nil
        onPlayerToggleFavorite = nil
        onPlayerToggleStats = nil
        onPlayerToggleFullScreen = nil
        onPlayerEscape = nil
        onPlayerReload = nil
        onPlayerOSD = nil
        canPiP = false
        isPiPActive = false
        isPaused = false
        isMuted = false
        isAspectFill = false
        isCurrentRoomFavorite = false
        isStatsHUDVisible = false
        hasMultipleQualities = false
        hasMultipleLines = false
    }

    func postPlayerOSD(_ message: String, systemImage: String) {
        onPlayerOSD?(message, systemImage)
    }

    // Convenience dispatchers for SwiftUI Commands
    func selectPlatform(_ platform: LivePlatform) { onSelectPlatform?(platform) }
    func selectFavorites() { onSelectFavorites?() }
    func selectHistory() { onSelectHistory?() }
    func focusSearch() { onFocusSearch?() }
    func refresh() { onRefresh?() }
    func returnToBrowse() { onReturnToBrowse?() }
    func closeActiveRoom() { onCloseActiveRoom?() }
    func previousOpenedRoom() { onPreviousOpenedRoom?() }
    func nextOpenedRoom() { onNextOpenedRoom?() }
    func previousCategory() { onPreviousCategory?() }
    func nextCategory() { onNextCategory?() }
    func toggleSidebar() { onToggleSidebar?() }
    func toggleAlwaysOnTop() { onToggleAlwaysOnTop?() }
    func openSettings() { onOpenSettings?() }
    func openAccounts() { onOpenAccounts?() }
    func toggleShortcutsHelp() { onToggleShortcutsHelp?() }

    func dispatch(_ action: ResolvedShortcutAction) {
        switch action {
        case .playerTogglePause: onPlayerTogglePause?()
        case .playerEscape: onPlayerEscape?()
        case .playerVolumeDelta(let delta): onPlayerVolumeDelta?(delta)
        case .playerToggleMute: onPlayerToggleMute?()
        case .playerToggleFullScreen: onPlayerToggleFullScreen?()
        case .playerTogglePiP: onPlayerTogglePiP?()
        case .playerReload: onPlayerReload?()
        case .playerJumpToLiveEdge: onPlayerJumpToLiveEdge?()
        case .playerCycleQuality: onPlayerCycleQuality?()
        case .playerNextLine: onPlayerNextLine?()
        case .playerToggleAspectFill: onPlayerToggleAspectFill?()
        case .playerToggleFavorite: onPlayerToggleFavorite?()
        case .toggleAlwaysOnTop: onToggleAlwaysOnTop?()
        case .playerToggleStats: onPlayerToggleStats?()
        case .focusSearch: onFocusSearch?()
        case .previousCategory: onPreviousCategory?()
        case .nextCategory: onNextCategory?()
        case .exitSearch: onExitSearch?()
        case .closeActiveRoom: onCloseActiveRoom?()
        case .nextOpenedRoom: onNextOpenedRoom?()
        case .previousOpenedRoom: onPreviousOpenedRoom?()
        case .selectFavorites: onSelectFavorites?()
        case .selectHistory: onSelectHistory?()
        }
    }
}

struct PureLiveCommands: Commands {
    @ObservedObject var center: AppCommandCenter

    var body: some Commands {
        CommandGroup(replacing: .newItem) {}

        CommandGroup(replacing: .appSettings) {
            Button("设置…") {
                center.openSettings()
            }
            .keyboardShortcut(",", modifiers: .command)
        }

        CommandGroup(after: .appSettings) {
            Button("平台账号…") {
                center.openAccounts()
            }
            .keyboardShortcut("a", modifiers: [.command, .shift])
        }

        CommandGroup(replacing: .sidebar) {
            Button("显示/隐藏侧边栏") {
                center.toggleSidebar()
            }
            .keyboardShortcut("b", modifiers: .command)
            .disabled(!center.canToggleSidebar)
        }

        CommandGroup(after: .sidebar) {
            Button(center.isAlwaysOnTop ? "取消窗口置顶" : "窗口置顶") {
                center.toggleAlwaysOnTop()
            }
            .keyboardShortcut("t", modifiers: [.command, .control])
            .disabled(center.isVideoFullScreen)
        }

        CommandMenu("导航") {
            Button("哔哩哔哩") { center.selectPlatform(.bilibili) }
                .keyboardShortcut("1", modifiers: .command)
            Button("虎牙") { center.selectPlatform(.huya) }
                .keyboardShortcut("2", modifiers: .command)
            Button("斗鱼") { center.selectPlatform(.douyu) }
                .keyboardShortcut("3", modifiers: .command)
            Button("抖音") { center.selectPlatform(.douyin) }
                .keyboardShortcut("4", modifiers: .command)

            Divider()

            Button("关注") { center.selectFavorites() }
                .keyboardShortcut("b", modifiers: [.command, .option])
            Button("观看历史") { center.selectHistory() }
                .keyboardShortcut("y", modifiers: .command)

            Divider()

            Button("搜索直播间") { center.focusSearch() }
                .keyboardShortcut("f", modifiers: .command)
            Button("刷新") { center.refresh() }
                .keyboardShortcut("r", modifiers: .command)

            Divider()

            Button("返回浏览页") { center.returnToBrowse() }
                .keyboardShortcut("[", modifiers: .command)
                .disabled(!center.isWatching)
            Button("上一个已打开直播间") { center.previousOpenedRoom() }
                .keyboardShortcut("[", modifiers: [.command, .shift])
                .disabled(center.openedRoomCount < 2)
            Button("下一个已打开直播间") { center.nextOpenedRoom() }
                .keyboardShortcut("]", modifiers: [.command, .shift])
                .disabled(center.openedRoomCount < 2)
            Button("关闭当前直播间") { center.closeActiveRoom() }
                .disabled(!center.isWatching)

            Divider()

            Button("上一个分类") { center.previousCategory() }
                .keyboardShortcut(.leftArrow, modifiers: .option)
                .disabled(!center.canCycleCategories)
            Button("下一个分类") { center.nextCategory() }
                .keyboardShortcut(.rightArrow, modifiers: .option)
                .disabled(!center.canCycleCategories)
        }

        CommandMenu("播放") {
            Button(center.isPaused ? "继续播放" : "暂停") {
                center.onPlayerTogglePause?()
            }
            .disabled(!center.isWatching)

            Button(center.isMuted ? "取消静音" : "静音") {
                center.onPlayerToggleMute?()
            }
            .disabled(!center.isWatching)

            Button("增大音量") {
                center.onPlayerVolumeDelta?(0.10)
            }
            .disabled(!center.isWatching)

            Button("减小音量") {
                center.onPlayerVolumeDelta?(-0.10)
            }
            .disabled(!center.isWatching)

            Divider()

            Button("回到直播前沿 (LIVE)") {
                center.onPlayerJumpToLiveEdge?()
            }
            .disabled(!center.isWatching)

            Button("切换画质") {
                center.onPlayerCycleQuality?()
            }
            .disabled(!center.isWatching || !center.hasMultipleQualities)

            Button("切换下一条线路") {
                center.onPlayerNextLine?()
            }
            .disabled(!center.isWatching || !center.hasMultipleLines)

            Button(center.isAspectFill ? "适应窗口" : "铺满画面") {
                center.onPlayerToggleAspectFill?()
            }
            .disabled(!center.isWatching)

            Divider()

            Button(center.isPiPActive ? "退出画中画" : "画中画") {
                center.onPlayerTogglePiP?()
            }
            .keyboardShortcut("p", modifiers: [.command, .control])
            .disabled(!center.isWatching || (!center.canPiP && !center.isPiPActive))

            Button(center.isCurrentRoomFavorite ? "取消关注当前主播" : "关注当前主播") {
                center.onPlayerToggleFavorite?()
            }
            .keyboardShortcut("d", modifiers: .command)
            .disabled(!center.isWatching)

            Button(center.isStatsHUDVisible ? "隐藏诊断信息" : "显示诊断信息") {
                center.onPlayerToggleStats?()
            }
            .keyboardShortcut("i", modifiers: .command)
            .disabled(!center.isWatching)
        }

        CommandGroup(after: .help) {
            Button("快捷键一览") {
                center.toggleShortcutsHelp()
            }
            .keyboardShortcut("/", modifiers: .command)
        }
    }
}

struct WindowShortcutMonitor: NSViewRepresentable {
    var onKeyStroke: (ShortcutKeyStroke, Bool, Bool) -> Bool

    func makeNSView(context: Context) -> MonitorView {
        let view = MonitorView()
        view.onKeyStroke = onKeyStroke
        return view
    }

    func updateNSView(_ nsView: MonitorView, context: Context) {
        nsView.onKeyStroke = onKeyStroke
    }

    final class MonitorView: NSView {
        var onKeyStroke: ((ShortcutKeyStroke, Bool, Bool) -> Bool)?
        nonisolated(unsafe) private var monitor: Any?

        override func hitTest(_ point: NSPoint) -> NSView? {
            nil
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            syncMonitor()
        }

        override func removeFromSuperview() {
            removeMonitor()
            super.removeFromSuperview()
        }

        deinit {
            if let monitor {
                NSEvent.removeMonitor(monitor)
            }
        }

        private func syncMonitor() {
            if window != nil {
                guard monitor == nil else { return }
                monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                    guard let self,
                          let window = self.window,
                          event.window === window else {
                        return event
                    }
                    let isTextInputFocused = window.firstResponder is NSTextView
                    let hasAttachedSheet = (window.attachedSheet?.isVisible == true)
                    let stroke = ShortcutKeyStroke(
                        keyCode: event.keyCode,
                        characters: event.charactersIgnoringModifiers ?? "",
                        modifiers: event.modifierFlags
                    )
                    if self.onKeyStroke?(stroke, isTextInputFocused, hasAttachedSheet) == true {
                        return nil
                    }
                    return event
                }
            } else {
                removeMonitor()
            }
        }

        private func removeMonitor() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
        }
    }
}

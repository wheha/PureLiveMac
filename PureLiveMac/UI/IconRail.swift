import AppKit
import SwiftUI

enum RailItem: String, CaseIterable, Identifiable {
    case home
    case live
    case favorites
    case history

    var id: String { rawValue }

    var title: String {
        switch self {
        case .home: return "首页"
        case .live: return "直播"
        case .favorites: return "关注"
        case .history: return "历史"
        }
    }

    var icon: String {
        switch self {
        case .home: return "house.fill"
        case .live: return "play.rectangle.fill"
        case .favorites: return "heart.fill"
        case .history: return "clock.arrow.circlepath"
        }
    }
}

struct IconRail: View {
    let selection: RailItem
    var forcedTooltip: RailItem? = nil
    let onSelect: (RailItem) -> Void

    @State private var hovering: RailItem?
    @State private var tooltip: RailItem?
    @State private var hoverTask: Task<Void, Never>?

    var body: some View {
        VStack(spacing: 4) {
            ForEach(RailItem.allCases) { item in
                railButton(item)
            }
            Spacer()
        }
        .padding(.top, 30)
        .frame(width: 64)
        .background(WhiteTheme.canvas)
        .background(RailPointerMonitor(onPointerOutside: clearHover))
        .zIndex(40)
        .onHover { inside in
            if !inside { clearHover() }
        }
        .onDisappear { clearHover() }
    }

    private func railButton(_ item: RailItem) -> some View {
        Button {
            clearHover()
            onSelect(item)
        } label: {
            VStack(spacing: 2) {
                Image(systemName: item.icon)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(selection == item ? WhiteTheme.text : WhiteTheme.secondary)
                    .frame(width: 40, height: 40)
                    .background(selection == item ? WhiteTheme.selected : Color.clear)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                Text(item.title)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(visibleTooltip == item ? WhiteTheme.text : Color.clear)
                    .frame(height: 12)
                    .accessibilityHidden(visibleTooltip != item)
            }
            .frame(width: 56)
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .onHover { inside in
            hoverTask?.cancel()
            if inside {
                hovering = item
                hoverTask = Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 550_000_000)
                    guard !Task.isCancelled, hovering == item else { return }
                    tooltip = item
                }
            } else if hovering == item {
                clearHover()
            }
        }
        .accessibilityLabel(item.title)
    }

    private var visibleTooltip: RailItem? {
        forcedTooltip ?? tooltip
    }

    private func clearHover() {
        hoverTask?.cancel()
        hovering = nil
        tooltip = nil
    }
}

private struct RailPointerMonitor: NSViewRepresentable {
    var onPointerOutside: () -> Void

    func makeNSView(context: Context) -> MonitorView {
        let view = MonitorView()
        view.onPointerOutside = onPointerOutside
        return view
    }

    func updateNSView(_ nsView: MonitorView, context: Context) {
        nsView.onPointerOutside = onPointerOutside
    }

    final class MonitorView: NSView {
        var onPointerOutside: (() -> Void)?
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window?.acceptsMouseMovedEvents = true
            if monitor == nil {
                monitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged, .leftMouseUp]) { [weak self] event in
                    self?.clearIfPointerOutside()
                    return event
                }
            }
            clearIfPointerOutside()
        }

        override func removeFromSuperview() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
            super.removeFromSuperview()
        }

        private func clearIfPointerOutside() {
            guard let window else { return }
            let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
            if !bounds.contains(point) {
                DispatchQueue.main.async { [weak self] in
                    self?.onPointerOutside?()
                }
            }
        }
    }
}

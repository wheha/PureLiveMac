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
        VStack(spacing: 6) {
            ForEach(RailItem.allCases) { item in
                railButton(item)
            }
            Spacer()
        }
        .padding(.top, 30)
        .frame(width: 64)
        .background(WhiteTheme.canvas)
        .overlay(alignment: .topLeading) {
            if let item = visibleTooltip {
                tooltipLabel(item)
                    .offset(x: 52, y: tooltipOffsetY(item))
                    .allowsHitTesting(false)
            }
        }
        .zIndex(40)
        .onDisappear { hoverTask?.cancel() }
    }

    private func railButton(_ item: RailItem) -> some View {
        Button {
            onSelect(item)
        } label: {
            Image(systemName: item.icon)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(selection == item ? WhiteTheme.text : WhiteTheme.secondary)
                .frame(width: 40, height: 40)
                .background(selection == item ? WhiteTheme.selected : Color.clear)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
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
                hovering = nil
                tooltip = nil
            }
        }
        .accessibilityLabel(item.title)
    }

    private func tooltipLabel(_ item: RailItem) -> some View {
        Text(item.title)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(.white)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(Color.black.opacity(0.86))
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .shadow(color: .black.opacity(0.18), radius: 6, y: 1)
            .fixedSize()
    }

    private func tooltipOffsetY(_ item: RailItem) -> CGFloat {
        let index = CGFloat(RailItem.allCases.firstIndex(of: item) ?? 0)
        return 30 + index * 46 + 9
    }

    private var visibleTooltip: RailItem? {
        forcedTooltip ?? tooltip
    }
}

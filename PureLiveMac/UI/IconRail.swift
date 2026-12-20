import SwiftUI

enum RailItem: String, CaseIterable, Identifiable {
    case explore
    case favorites
    case history

    var id: String { rawValue }

    var title: String {
        switch self {
        case .explore: return "探索"
        case .favorites: return "关注"
        case .history: return "历史"
        }
    }

    var icon: String {
        switch self {
        case .explore: return "safari"
        case .favorites: return "star"
        case .history: return "clock"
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
        .padding(.top, 2)
        .frame(width: 44)
        .background(Color.clear)
        .onDisappear { hoverTask?.cancel() }
    }

    private func railButton(_ item: RailItem) -> some View {
        Button {
            onSelect(item)
        } label: {
            Image(systemName: item.icon)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(selection == item ? ChromeTheme.text : ChromeTheme.muted)
                .frame(width: 32, height: 32)
                .background(selection == item ? ChromeTheme.selectedRow : Color.clear)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .overlay(alignment: .leading) {
            if visibleTooltip == item {
                Text(item.title)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(ChromeTheme.text)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color(red: 0.16, green: 0.16, blue: 0.18))
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .stroke(ChromeTheme.line, lineWidth: 1)
                    )
                    .offset(x: 38)
                    .fixedSize()
                    .allowsHitTesting(false)
            }
        }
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
        .help(item.title)
        .zIndex(visibleTooltip == item ? 1 : 0)
    }

    private var visibleTooltip: RailItem? {
        forcedTooltip ?? tooltip
    }
}

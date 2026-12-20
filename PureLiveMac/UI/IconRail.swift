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
    let onSelect: (RailItem) -> Void

    var body: some View {
        VStack(spacing: 4) {
            ForEach(RailItem.allCases) { item in
                Button {
                    onSelect(item)
                } label: {
                    VStack(spacing: 2) {
                        Image(systemName: item.icon)
                            .font(.system(size: 13, weight: .semibold))
                        Text(item.title)
                            .font(.system(size: 9, weight: .medium))
                    }
                    .foregroundStyle(selection == item ? ChromeTheme.text : ChromeTheme.muted)
                    .frame(width: 36, height: 36)
                    .background(selection == item ? ChromeTheme.selectedRow : Color.clear)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(.plain)
                .help(item.title)
            }
            Spacer()
        }
        .padding(.top, 2)
        .frame(width: 44)
        .background(Color.clear)
    }
}

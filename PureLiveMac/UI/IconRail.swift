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
        VStack(spacing: 10) {
            ForEach(RailItem.allCases) { item in
                Button {
                    onSelect(item)
                } label: {
                    VStack(spacing: 4) {
                        Image(systemName: item.icon)
                            .font(.system(size: 15, weight: .semibold))
                        Text(item.title)
                            .font(.system(size: 10, weight: .medium))
                    }
                    .foregroundStyle(selection == item ? ChromeTheme.text : ChromeTheme.muted)
                    .frame(width: 48, height: 48)
                    .background(selection == item ? ChromeTheme.selectedRow : Color.clear)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
                .help(item.title)
            }
            Spacer()
        }
        .padding(.top, 12)
        .frame(width: 64)
        .background(Color(red: 0.07, green: 0.07, blue: 0.08))
        .overlay(alignment: .trailing) {
            Rectangle().fill(ChromeTheme.line).frame(width: 1)
        }
    }
}

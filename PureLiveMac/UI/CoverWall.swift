import SwiftUI

struct CoverWall: View {
    let rooms: [LiveRoom]
    let favorite: (LiveRoom) -> Bool
    let onOpen: (LiveRoom) -> Void
    let onFavorite: (LiveRoom) -> Void
    var onReachEnd: (() -> Void)? = nil

    var body: some View {
        GeometryReader { geo in
            let columns = columnCount(for: geo.size.width)
            let spacing: CGFloat = 16
            let inset: CGFloat = 20
            let usable = max(geo.size.width - inset * 2, 1)
            let cardWidth = (usable - spacing * CGFloat(columns - 1)) / CGFloat(columns)

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    ForEach(Array(rows(columns: columns).enumerated()), id: \.offset) { _, row in
                        HStack(alignment: .top, spacing: spacing) {
                            ForEach(row) { room in
                                RoomCard(
                                    room: room,
                                    favorite: favorite(room),
                                    onOpen: { onOpen(room) },
                                    onFavorite: { onFavorite(room) }
                                )
                                .frame(width: cardWidth, alignment: .top)
                            }
                            if row.count < columns {
                                Spacer(minLength: 0)
                            }
                        }
                    }
                    Color.clear
                        .frame(height: 1)
                        .onAppear { onReachEnd?() }
                }
                .padding(inset)
            }
        }
    }

    private func columnCount(for width: CGFloat) -> Int {
        if width >= 1080 { return 4 }
        if width >= 760 { return 3 }
        return 2
    }

    private func rows(columns: Int) -> [[LiveRoom]] {
        stride(from: 0, to: rooms.count, by: columns).map { start in
            Array(rooms[start..<min(start + columns, rooms.count)])
        }
    }
}

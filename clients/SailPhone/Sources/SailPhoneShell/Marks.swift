import SailAPI
import SailTouchLook
import SwiftUI

/// The company's tile: its monogram in the ink turned over, the one mark that stands for the company.
/// A tile is a mark and keeps its side, so its letters keep theirs whatever the type size (as a disc's initials do).
public struct CompanyTile: View {
    let company: Company
    var side = TouchIcon.tile
    @Environment(\.look) private var look

    public init(company: Company, side: Double = TouchIcon.tile) {
        self.company = company
        self.side = side
    }

    public var body: some View {
        Text(company.monogram)
            .font(Font(TouchFont.sans(.labelStrong, size: TouchScale.points(13))))
            .foregroundStyle(Color(look.onInverse))
            .frame(width: side, height: side)
            .background(Color(look.inverse), in: RoundedRectangle(cornerRadius: Look.Corner.tile))
            .accessibilityHidden(true)
    }
}

/// A person's avatar: their initials on the strong well in the secondary ink, as the kit draws it.
public struct PersonAvatar: View {
    let name: String
    var side = TouchIcon.tile
    @Environment(\.look) private var look

    public init(name: String, side: Double = TouchIcon.tile) {
        self.name = name
        self.side = side
    }

    public var body: some View {
        let mark = look.avatarInitials
        Text(Initials.of(name))
            .font(Initials.font(side: side))
            .foregroundStyle(Color(mark.ink))
            .frame(width: side, height: side)
            .background(mark.fill.map { Color($0) } ?? .clear, in: Circle())
            .accessibilityHidden(true)
    }
}

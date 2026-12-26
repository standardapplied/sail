import SailAPI
import SailTouchLook
import SwiftUI

/// The company's tile: its monogram in the ink turned over, the one mark that stands for the company.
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
            .sailText(.labelStrong)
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
        initials
            .foregroundStyle(Color(mark.ink))
            .frame(width: side, height: side)
            .background(mark.fill.map { Color($0) } ?? .clear, in: Circle())
            .accessibilityHidden(true)
    }

    /// The initials: in the small style at the rail's side, where the avatar stands beside its name; at any other side drawn to it, as
    /// a mark is (``initialsPart`` of its side), so they fill a row's small disc and the Account page's large one alike.
    @ViewBuilder private var initials: some View {
        if side == TouchIcon.tile {
            Text(Self.initials(name)).sailText(.small.weighted(.semibold))
        } else {
            Text(Self.initials(name)).font(Font(TouchFont.sans(.labelStrong, size: side * Self.initialsPart)))
        }
    }

    /// How tall the initials stand in a disc not at the rail's side, as a part of its side.
    static let initialsPart = 0.38

    /// The first letters of a name's first two words; of one word, its first letter.
    static func initials(_ name: String) -> String {
        let words = name.split(whereSeparator: \.isWhitespace)
        return String(words.prefix(2).compactMap(\.first)).uppercased()
    }
}

import SailAPI
import SailTouchLook
import SwiftUI

/// The company's tile: its monogram in the ink turned over, the one mark that stands for the company.
public struct CompanyTile: View {
    let company: Company
    var side = Look.Size.railTile + 4
    @Environment(\.look) private var look

    public init(company: Company, side: Double = Look.Size.railTile + 4) {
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
    var side = Look.Size.railTile + 4
    @Environment(\.look) private var look

    public init(name: String, side: Double = Look.Size.railTile + 4) {
        self.name = name
        self.side = side
    }

    public var body: some View {
        let mark = look.avatarInitials
        Text(Self.initials(name))
            .sailText(.small.weighted(.semibold))
            .foregroundStyle(Color(mark.ink))
            .frame(width: side, height: side)
            .background(mark.fill.map { Color($0) } ?? .clear, in: Circle())
            .accessibilityHidden(true)
    }

    /// The first letters of a name's first two words; of one word, its first letter.
    static func initials(_ name: String) -> String {
        let words = name.split(whereSeparator: \.isWhitespace)
        return String(words.prefix(2).compactMap(\.first)).uppercased()
    }
}

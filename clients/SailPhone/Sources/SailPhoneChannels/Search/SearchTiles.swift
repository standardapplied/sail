import SailDesign
import SailPhoneShell
import SailTouchLook
import SwiftUI

/// What the Search tab shows before it is asked anything (owner, 27 Dec, with the tile grid of the reference): the company's places
/// the tab bar does not reach, each a tile that opens it over Search; the person's earlier searches while the field is focused and
/// they have some; and, once words are asked, what the server found.
enum SearchShows: Equatable {
    case tiles, before, asked

    /// What shows with the field `focused` or not, with `searches` made before or none, `asks` once the field's words are asked of
    /// the server (two characters and more); `tiles` where the page has them (the Search tab's, not a channel's). Fewer words than
    /// that leave the page as it was.
    init(focused: Bool, searches: Bool, asks: Bool, tiles: Bool) {
        if asks {
            self = .asked
        } else if tiles, !(focused && searches) {
            self = .tiles
        } else {
            self = .before
        }
    }
}

/// The tiles' places, in the drawing's order: only those that lead somewhere real today, each its own destination's title and glyph.
/// Tasks live on each channel's board and people have no page of their own on the phone yet, so neither has a tile.
enum SearchTiles {
    static let places: [PhoneDestination] = [.knowledge(.top(.company)), .artifacts(thread: nil), .agents, .configure(.skills), .configure(.computers), .configure(.home)]
}

/// The tiles in two columns on the grouped ground (one at the accessibility type sizes, where a name of one word would otherwise break
/// or be cut); an odd count leaves the last cell empty. Each opens its place over Search.
struct SearchTileGrid: View {
    let open: (PhoneDestination) -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let column = GridItem(.flexible(), spacing: SearchTileMeasure.gap)
        let columns = Array(repeating: column, count: SearchTileMeasure.columns(typeSize.isAccessibilitySize))
        LazyVGrid(columns: columns, spacing: SearchTileMeasure.gap) {
            ForEach(SearchTiles.places, id: \.self) { place in
                SearchTile(place: place) { open(place) }
            }
        }
        .padding(.horizontal, Look.Space.l)
        .padding(.vertical, Look.Space.s)
    }
}

/// A place's tile: a card of the surface on the grouped ground, its corner the phone card's, continuous, under a hairline and the
/// faintest lift; the place's name top-leading in the label's medium weight and its one glyph bottom-leading in the secondary ink.
/// The whole tile is the target; pressed, it takes the pressed fill.
private struct SearchTile: View {
    let place: PhoneDestination
    let action: () -> Void
    @Environment(\.look) private var look
    @ScaledMetric(relativeTo: .body) private var height = SearchTileMeasure.height

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: Look.Space.s) {
                Text(place.title)
                    .sailText(.label)
                    .foregroundStyle(Color(look.text))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Image(systemName: place.symbol.rawValue)
                    .font(TouchFont.symbol(points: SearchTileMeasure.glyph))
                    .symbolInk(place.symbol, Color(look.textSecondary))
                    .padding(.leading, -SearchTileMeasure.bearing)
                    .accessibilityHidden(true)
            }
            .padding(Look.Space.l)
            .frame(maxWidth: .infinity, minHeight: height, alignment: .topLeading)
            .contentShape(TouchCard.shape)
        }
        .buttonStyle(SearchTilePress())
        .accessibilityLabel(place.title)
        .accessibilityIdentifier("search-tile-" + place.title.lowercased())
    }
}

/// A tile's ground and its press: the surface, the pressed fill over it while a finger is down, the hairline edge, and the raised
/// depth's contact layer alone as its lift, the faintest the design has.
private struct SearchTilePress: ButtonStyle {
    @Environment(\.look) private var look

    func makeBody(configuration: Configuration) -> some View {
        let lift = Look.Shadow.raised.layers(look).last
        let blur = (lift?.blur ?? 0) / 2
        configuration.label
            .background(Color(look.surface), in: TouchCard.shape)
            .overlay { if configuration.isPressed { TouchCard.shape.fill(Color(look.fillPressed)) } }
            .overlay { TouchCard.shape.strokeBorder(Color(look.separator), lineWidth: Look.hairline) }
            .shadow(color: lift.map { Color($0.color) } ?? .clear, radius: blur, x: 0, y: lift?.y ?? 0)
    }
}

/// A tile's measures: its height at the default type size (it grows with its words), the gap between tiles, its glyph's points (the
/// drawing's 24 against the name's 17, a symbol not following Dynamic Type), and how many columns the tiles stand in.
enum SearchTileMeasure {
    static let height = 112.0
    static let gap = 14.0
    static let glyph = 24.0
    /// The room a symbol at ``glyph`` keeps before its ink (its side bearing): taken back, so its ink stands on the name's leading
    /// edge, as measured on the frames.
    static let bearing = 1.5

    /// Two columns; one at the accessibility type sizes.
    static func columns(_ accessibility: Bool) -> Int {
        accessibility ? 1 : 2
    }
}

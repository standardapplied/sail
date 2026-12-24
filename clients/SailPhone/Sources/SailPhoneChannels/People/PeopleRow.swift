import SailDesign
import SailTouchChat
import SailTouchLook
import SwiftUI

/// How People and agents and the pages it pushes lay out: the room under the sheet's grabber (or the page's bar) before the first
/// section's head, a group's gap under the grabber, so the head never crowds it; every list's sides at a page row's inset; and each
/// row's face, its gap to the name, its least height and the room above and below it, the same on every page.
enum PeopleMeasure {
    /// Under the sheet's grabber, before the first head's own room: the grabber's 5 pt at its 5 pt from the edge, then this and the
    /// head's, so its words stand about 24 pt under it.
    static let underGrabber = Look.Space.l
    /// Under a pushed page's bar, before its first head's own room: none, the bar's own room under its glass making the head's words
    /// stand about as far under it as the sheet's under the grabber.
    static let underBar = 0.0
    static let side = Look.Space.xl
    static let face = Look.Size.railTile
    static let faceGap = Look.Space.m
    static let rowHeight = Look.Size.rowTwoLine
    static let rowPadding = Look.Space.xs
}

/// A row of People and agents and of its pages: the member's face, their name and the line under it, why under that where an agent is
/// paused, then what is said in the error ink (`under`: the server's refusal of what the row offered); at its end what it offers, or a
/// chevron where a tap leads somewhere. One row for every page, so a name moves nowhere between the sheet and the page it pushes.
struct PeopleRow<Under: View, Offer: View>: View {
    let face: PeopleRoster.Face
    let name: String
    let said: String?
    var why: String?
    var leads = false
    @ViewBuilder var under: Under
    @ViewBuilder var offer: Offer
    @Environment(\.look) private var look

    var body: some View {
        HStack(spacing: PeopleMeasure.faceGap) {
            PeopleFaceView(face: face, side: PeopleMeasure.face)
            VStack(alignment: .leading, spacing: 0) {
                Text(name)
                    .sailText(.label)
                    .foregroundStyle(Color(look.text))
                    .lineLimit(1)
                if let said { secondary(said) }
                if let why { secondary(why) }
                under
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            offer
            if leads {
                Image(systemName: Symbol.chevronTrailing.rawValue)
                    .sailSymbol(.xs, weight: .semibold)
                    .foregroundStyle(Color(look.textTertiary))
                    .accessibilityHidden(true)
            }
        }
        .padding(.vertical, PeopleMeasure.rowPadding)
        .frame(minHeight: PeopleMeasure.rowHeight)
        .contentShape(Rectangle())
    }

    private func secondary(_ line: String) -> some View {
        Text(line)
            .sailText(.small)
            .foregroundStyle(Color(look.textSecondary))
            .lineLimit(1)
    }
}

extension PeopleRow where Under == EmptyView, Offer == EmptyView {
    init(face: PeopleRoster.Face, name: String, said: String?) {
        self.init(face: face, name: name, said: said, under: { EmptyView() }, offer: { EmptyView() })
    }
}

/// What a row says in the error ink under its name: the server's refusal of what it offered, in its words.
struct RowRefusal: View {
    let words: String?
    @Environment(\.look) private var look

    var body: some View {
        if let words {
            Text(words)
                .sailText(.small)
                .foregroundStyle(Color(look.error))
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// A page People and agents pushes, laid out as the sheet is: its rows lazily in a scroll on the sheet's ground, at the sheet's sides,
/// its first head under the page's bar where the sheet's stands under its grabber.
struct PeoplePage<Content: View>: View {
    @ViewBuilder var content: Content
    @Environment(\.look) private var look

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) { content }
                .padding(.horizontal, PeopleMeasure.side)
                .padding(.top, PeopleMeasure.underBar)
                .padding(.bottom, PeopleMeasure.side)
        }
        .background(Color(look.surface))
    }
}

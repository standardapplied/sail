import SailControls
import SailDesign
import SailLook
import SailPanels
import SwiftUI

extension ConfigureModel {
    /// The crumb of what is opened over the page chosen: the page, which goes back to its list.
    var crumb: Kit.PlaceLine.Crumb {
        Kit.PlaceLine.Crumb(chosen.title, identifier: ShellIDs.configureCrumb) { [self] in backToList() }
    }

    /// The row a form edits, between its page's crumb and its title (Agents › Deal Desk › Edit): it goes back to the row's page,
    /// as the form's Cancel and Escape do.
    func editing(_ name: String) -> Kit.PlaceLine.Crumb {
        Kit.PlaceLine.Crumb(name, identifier: ShellIDs.configureEdited) { [self] in back() }
    }
}

/// What a page opened from a row of a list shows for where it stands (``OpenedPageState``): three rows of skeleton while its list
/// is read, the server's words with Try again where it could not be, that it is gone once the list is read without it; shown,
/// `content`, fading in where the skeleton showed.
struct OpenedRead<Content: View>: View {
    let state: OpenedPageState?
    /// What the drive finds its loader by, what VoiceOver hears of it, and what a failure is titled.
    let loader: String, reading: String, unread: String
    let gone: (title: String, words: String)
    let again: @MainActor () -> Void
    @ViewBuilder let content: Content
    @State private var arrived = false

    var body: some View {
        switch state {
        case .reading?, nil:
            Kit.Loader(Array(repeating: .page(glyph: false), count: 3), waitsOn: FoundationWords.waitingOn, said: reading, identifier: loader) {
                arrived = true
            }
        case let .failed(words, mayTryAgain)?:
            PageNotice(title: unread, words: words, failed: true, action: mayTryAgain ? FoundationWords.tryAgain : nil, press: again)
        case .gone?:
            PageNotice(title: gone.title, words: gone.words)
        case .shown?:
            content.transition(Kit.arrival(arrived))
        }
    }
}

extension OpenedRead {
    /// Of a row of `page`, whose list holds `listed`.
    init(
        state: OpenedPageState?, page: ConfigurePage, listed: String, gone: (title: String, words: String), again: @escaping @MainActor () -> Void,
        @ViewBuilder content: () -> Content
    ) {
        self.init(
            state: state, loader: ShellIDs.configureLoader(page), reading: FoundationWords.reading(listed), unread: FoundationWords.unread(listed), gone: gone, again: again,
            content: content
        )
    }
}

/// A quiet line of a page over its list: why something is not said or offered, with Try again where asking again may mend it.
struct PageNote: View {
    let words: String
    var again: (() -> Void)?
    @Environment(\.look) private var look

    var body: some View {
        HStack(spacing: Look.Space.m) {
            Text(words).font(.interface(.small)).foregroundStyle(Color(look.textSecondary)).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if let again { Kit.Button(FoundationWords.tryAgain, size: .small, action: again) }
        }
        .accessibilityElement(children: .contain)
    }
}

/// What a row's page says of what it is of (``PageFact``), a row a fact in one box: what it is in the secondary ink and, at its
/// end, its value, cut in its middle where it is long (a list of hosts, an address) and whole on hover.
struct FactRows: View {
    let facts: [PageFact]
    @Environment(\.look) private var look

    var body: some View {
        PageSection {
            ForEach(facts) { fact in
                PageLine(title: fact.title, quiet: true) {
                    Text(fact.value).font(.digits(.label)).foregroundStyle(Color(look.text)).truncationMode(.middle).tip(fact.value)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }
}

/// A one-line row of a row's page, the main list's measures: what it names (a fact's in the secondary ink, `quiet`; anything else
/// in the ink) and at its end its value or its control; under it, why the last thing asked of it was refused.
struct PageLine<Trailing: View>: View {
    let title: String
    var detail: String?
    var quiet = false
    var failed: String?
    @ViewBuilder let trailing: Trailing
    @Environment(\.look) private var look

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: Look.Space.m) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(title).font(.interface(.label)).foregroundStyle(Color(quiet ? look.textSecondary : look.text))
                    if let detail { Text(detail).font(.interface(.small)).foregroundStyle(Color(look.textTertiary)) }
                }
                .layoutPriority(1)
                Spacer(minLength: 0)
                trailing
            }
            .lineLimit(1)
            .frame(minHeight: detail == nil ? ListRowMeasure.mainOneLine : ListRowMeasure.twoLine)
            if let failed { Kit.InlineError(failed).padding(.bottom, Look.Space.s) }
        }
        .padding(.horizontal, ListRowMeasure.mainInset)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

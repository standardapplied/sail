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
    let page: ConfigurePage
    /// What its list holds, as its loader and its failure name them.
    let listed: String
    let gone: (title: String, words: String)
    let again: @MainActor () -> Void
    @ViewBuilder let content: Content
    @State private var arrived = false

    var body: some View {
        switch state {
        case .reading?, nil:
            Kit.Loader(Array(repeating: .page(glyph: false), count: 3), waitsOn: FoundationWords.waitingOn, said: FoundationWords.reading(listed), identifier: ShellIDs.configureLoader(page)) {
                arrived = true
            }
        case let .failed(words, mayTryAgain)?:
            PageNotice(title: FoundationWords.unread(listed), words: words, failed: true, action: mayTryAgain ? FoundationWords.tryAgain : nil, press: again)
        case .gone?:
            PageNotice(title: gone.title, words: gone.words)
        case .shown?:
            content.transition(Kit.arrival(arrived))
        }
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

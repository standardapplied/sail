import SailDesign
import SailPanels

/// What a row of the Inbox says and offers, as the phone draws it: the model's ``InboxRowFacts`` read once into the words and acts a
/// row view shows, so the view holds no rule of its own.
struct InboxRowLook: Equatable {
    let id: String
    let title: String
    let detail: String
    let time: String
    let status: Status?
    /// The title at full weight: something in its thread the person has not read.
    let unread: Bool
    /// A write of it is under way: dimmed, and nothing offered.
    let pending: Bool
    /// The row asks the person: its glyph is the one flare.
    let asks: Bool
    /// Buttons under the row, for what can be settled without opening its thread: the acts its kind allows.
    let inline: [InboxAct]
    /// Under a swipe from the trailing edge: Mark done or Reopen, and Snooze where it has its ways.
    let swipe: Swipe
    /// The answers of its ask its row gives itself, as the ask's card words them; none where it is answered in its thread.
    let answers: [InboxAnswer]
    /// Every act, for the long press and for VoiceOver.
    let acts: [InboxAct]
    /// What became of a write of it that failed, to say under it.
    let note: Note?
    let voice: String

    struct Swipe: Equatable {
        let firm: InboxAct?
        let snoozes: [InboxAct]
    }

    enum Note: Equatable {
        case refused(String)
        case unconfirmed

        var words: String {
            switch self {
            case let .refused(words): words
            case .unconfirmed: "\(InboxWords.notConfirmed). \(InboxWords.notKnown)"
            }
        }

        /// What the person may do about it: let a refused write go, or ask again for one not known to have been taken.
        var resolution: String {
            switch self {
            case .refused: ThreadWords.discard
            case .unconfirmed: ThreadWords.askAgain
            }
        }
    }

    init(_ facts: InboxRowFacts) {
        id = facts.id
        title = facts.line.title
        detail = facts.line.place
        time = facts.line.time
        status = facts.line.status
        unread = facts.unread
        pending = facts.pending
        asks = [.ask, .approval, .waits].contains(facts.kind)
        acts = facts.acts
        answers = facts.answers
        swipe = Swipe(firm: acts.first { $0.snooze == nil }, snoozes: acts.filter { $0.snooze != nil })
        inline = [.waits, .limit].contains(facts.kind) ? acts.filter { $0.snooze == nil } : []
        voice = facts.voice
        note = switch facts.outcome {
        case let .refused(words)?: .refused(words)
        case .unconfirmed?: .unconfirmed
        case nil: nil
        }
    }
}

/// How a section of the list is headed: its words, and how many it holds once every page is read.
struct InboxSectionLook: Equatable {
    let head: String?
    let rows: [InboxRowLook]

    init(_ section: InboxPanelModel.Section, more: Bool) {
        head = section.head.map { more ? $0 : "\($0) · \(section.rows.count)" }
        rows = section.rows.map(InboxRowLook.init)
    }
}

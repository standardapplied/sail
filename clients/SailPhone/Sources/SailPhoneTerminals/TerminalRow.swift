import SailDesign
import SailPanels
import SailTouchChat
import SailTouchLook
import SwiftUI

/// A Cloud terminal's row: what runs in it as the design's mark, its title, the folder it is in or what it runs, how long since it
/// was opened or asked something, and, where it asks something of the person, one line saying so: the one strong mark in the flare
/// for what needs them, the danger's for a failure, quiet ones for done and a bell. It stands on Home's lines: the page's inset at
/// its sides, its mark in the marks' slot, its words a row's gap after it.
struct TerminalRow: View {
    let row: CloudTerminalsModel.Row
    var isChosen = false
    @Environment(\.look) private var look
    @Environment(\.dynamicTypeSize) private var dynamicType
    @ScaledMetric(relativeTo: .body) private var slot = ThreadRowMeasure.markSlot

    var body: some View {
        HStack(alignment: .top, spacing: ThreadRowMeasure.markGap) {
            LineIconView(icon: row.program.icon, size: TouchIcon.programMark)
                .foregroundStyle(Color(look.textSecondary))
                .frame(width: slot, height: TerminalRowMeasure.markHeight)
            VStack(alignment: .leading, spacing: Look.Size.touchLineGap) {
                // At an accessibility size the age goes under the title, which may then take two lines, so neither is cut to nothing.
                let layout = dynamicType.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: Look.Size.touchLineGap)) : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: Look.Space.s))
                layout {
                    Text(row.title)
                        .sailText(.label)
                        .foregroundStyle(Color(look.text))
                        .lineLimit(dynamicType.isAccessibilitySize ? 2 : 1)
                    if !dynamicType.isAccessibilitySize { Spacer(minLength: Look.Space.s) }
                    Text(Ago.short(Date.now.timeIntervalSince(row.wants?.at ?? row.createdAt)))
                        .sailText(.small)
                        .foregroundStyle(Color(look.textTertiary))
                        .monospacedDigit()
                }
                if let detail = row.detail {
                    Text(detail)
                        .sailText(.small)
                        .foregroundStyle(Color(look.textSecondary))
                        .lineLimit(dynamicType.isAccessibilitySize ? 3 : 1)
                }
                if let wants = row.wants { AttentionLine(wants: wants).padding(.top, 2) }
            }
        }
        .padding(.horizontal, ThreadRowMeasure.inset)
        .padding(.vertical, ThreadRowMeasure.vertical)
        .frame(maxWidth: .infinity, minHeight: Look.Size.bar, alignment: .topLeading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel(label)
        .accessibilityIdentifier("terminal-row-" + row.session)
    }

    private var label: String {
        [row.title, row.program.said, row.detail, row.wants.map(AttentionLine.said)].compactMap(\.self).joined(separator: ", ")
    }
}

/// What a terminal asks of the person, in a line: where it needs them, "Needs you" in flare (``NeedsYouWords``) and what the program
/// says after it in the secondary ink, cut at its end; else its glyph and its words.
struct AttentionLine: View {
    let wants: CloudTerminalsModel.Wants
    @Environment(\.look) private var look

    var body: some View {
        if wants.mark == .needsYou {
            Group {
                if let more = Self.after(wants) { NeedsYouWords.leading(look, then: more) } else { NeedsYouWords.text(look) }
            }
            .sailText(.small)
            .lineLimit(1)
            .truncationMode(.tail)
        } else {
            HStack(spacing: TouchMeasure.markGap) {
                mark
                Text(wants.said).sailText(.small).foregroundStyle(ink)
            }
        }
    }

    /// What follows "Needs you" for what needs the person: the program's own words, nil where they say just that.
    static func after(_ wants: CloudTerminalsModel.Wants) -> String? {
        wants.said == NeedsYouWords.said ? nil : wants.said
    }

    /// What VoiceOver says of it.
    static func said(_ wants: CloudTerminalsModel.Wants) -> String {
        guard wants.mark == .needsYou else { return wants.said }
        return [NeedsYouWords.said, after(wants)].compactMap(\.self).joined(separator: ", ")
    }

    @ViewBuilder
    private var mark: some View {
        switch wants.mark {
        case .needsYou:
            EmptyView()
        case .failed:
            LineIconView(icon: .error, size: 14).foregroundStyle(Color(look.error))
        case .done:
            LineIconView(icon: .check, size: 14).foregroundStyle(Color(look.textTertiary))
        case .bell:
            Image(Symbol.bell).sailSymbol(.xs).foregroundStyle(Color(look.textTertiary)).accessibilityHidden(true)
        }
    }

    private var ink: Color {
        switch wants.mark {
        case .needsYou: Color(look.text)
        case .failed: Color(look.error)
        case .done, .bell: Color(look.textSecondary)
        }
    }
}

/// What a sandbox's head says and offers beside its title, as the kit has it: the quiet line under it, and what may be asked of it.
struct SandboxFacts: Equatable {
    /// Whether it is kept, where it stands while it does not run, and what it was made from and where it is; nil where none applies.
    let line: String?
    /// What the person may ask of it, in the kit's order.
    let acts: [CloudTerminalsModel.Act]
    /// An ask of it is on its way: every other waits.
    let busy: Bool

    init(line: String?, acts: [CloudTerminalsModel.Act], busy: Bool) {
        self.line = line
        self.acts = acts
        self.busy = busy
    }

    init(_ group: CloudTerminalsModel.Group, acts: [CloudTerminalsModel.Act]) {
        let said = [group.kept ? CloudTerminalsWords.kept : nil, group.standing, group.place].compactMap(\.self)
        self.init(line: said.isEmpty ? nil : said.joined(separator: FoundationWords.between), acts: acts, busy: group.busy != nil)
    }

    /// What the head's long press and its actions to VoiceOver offer: each act, then the thread.
    var offers: [SandboxOffer] {
        acts.map { SandboxOffer(words: CloudTerminalsWords.said($0), act: $0) } + [SandboxOffer(words: "Open thread", act: nil)]
    }

    /// Start stands at the head's end, apart from its menu.
    var starts: Bool {
        acts.contains(.start)
    }
}

/// One thing a sandbox's head offers: an act asked of it, or its thread opened.
struct SandboxOffer: Equatable, Identifiable {
    let words: String
    let act: CloudTerminalsModel.Act?

    var id: String {
        words
    }
}

/// A sandbox's head, as Home's sections' heads are drawn: its thread's title in the strong label on the rows' words' line, its channel
/// quiet after it, a section head's height, on the page's ground; under them the quiet line of how it stands (``SandboxFacts``); at its
/// end, for one that is stopped, Start. At an accessibility size the channel and Start each go under its words, so none is cut to
/// nothing. A long press offers what may be asked of it, and its thread.
struct SandboxHead: View {
    let group: CloudTerminalsModel.Group
    let facts: SandboxFacts
    let ask: (CloudTerminalsModel.Act) -> Void
    let openThread: () -> Void
    @Environment(\.look) private var look
    @Environment(\.dynamicTypeSize) private var dynamicType
    @ScaledMetric(relativeTo: .body) private var slot = ThreadRowMeasure.markSlot
    @ScaledMetric(relativeTo: .body) private var height = ThreadRowMeasure.sectionHead

    var body: some View {
        let layout = large ? AnyLayout(VStackLayout(alignment: .leading, spacing: Look.Space.xs)) : AnyLayout(HStackLayout(spacing: Look.Space.s))
        layout {
            words
            if facts.starts {
                RowButton(CloudTerminalsWords.start) { ask(.start) }
                    .disabled(facts.busy)
                    .accessibilityLabel(Self.startSaid(group.title))
                    .accessibilityIdentifier("sandbox-start-" + group.id)
            }
        }
        .textCase(nil)
        .padding(.leading, ThreadRowMeasure.words(slot: slot))
        .padding(.trailing, ThreadRowMeasure.inset)
        .padding(.vertical, Look.Space.xs)
        .frame(maxWidth: .infinity, minHeight: height, alignment: .leading)
        .background(Color(look.ground))
        .contentShape(Rectangle())
        .contextMenu { offers }
    }

    /// What the long press offers, and VoiceOver as the head's actions.
    @ViewBuilder private var offers: some View {
        ForEach(facts.offers) { offer in
            Button(offer.words) { if let act = offer.act { ask(act) } else { openThread() } }.disabled(facts.busy && offer.act != nil)
        }
    }

    /// What Start is to VoiceOver, apart from every other's: whose sandbox it starts.
    static func startSaid(_ title: String) -> String {
        CloudTerminalsWords.start + " " + title
    }

    private var large: Bool {
        dynamicType.isAccessibilitySize
    }

    private var words: some View {
        let title = large
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: Look.Size.touchLineGap)) : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: Look.Space.s))
        return VStack(alignment: .leading, spacing: Look.Size.touchLineGap) {
            title {
                Text(group.title)
                    .sailText(.labelStrong)
                    .foregroundStyle(Color(look.text))
                    .lineLimit(large ? 3 : 1)
                if let channel = group.channelSaid {
                    Text(channel)
                        .sailText(.small)
                        .foregroundStyle(Color(look.textSecondary))
                        .lineLimit(1)
                        .layoutPriority(-1)
                }
            }
            if let line = facts.line {
                Text(line)
                    .sailText(.small)
                    .foregroundStyle(Color(look.textTertiary))
                    .lineLimit(large ? 3 : 1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([group.said, facts.line].compactMap(\.self).joined(separator: ", "))
        .accessibilityAddTraits(.isHeader)
        .accessibilityActions { offers }
        .accessibilityIdentifier("sandbox-" + group.id)
    }
}

/// A terminal row's own measure: its program's mark stands in a box as tall as the title's first line.
enum TerminalRowMeasure {
    static let markHeight = TouchMeasure.firstLine
}

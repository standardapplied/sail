import SailAPI
import SailDesign
import SailPanels
import SailTouchLook
import SwiftUI

/// A thread's composer: a growing field whose words show as they will read (typing `**strong**`, a backtick's code or `- ` makes the
/// style), an `@` that lists the members to mention and the things to refer to above it (``AtList``), the draft kept per thread, Send turned over to ink once there is
/// something to send. At rest it is one line, a capsule on the page's margin; it grows with its words to six lines and is a box then. Return on the software keyboard is a new line; on a hardware keyboard it sends, and Shift Return is a new line.
public struct ComposerView<Accessory: View>: View {
    private let thread: String
    private let facts: ComposerFacts
    private let mentions: MentionSource
    private let references: ReferenceSource
    private let drafts: ComposerDrafts
    private let send: (ComposerMessage) -> Void
    private let stop: () -> Void
    private let autofocus: Bool
    private let accessory: Accessory

    @State private var holder = ComposerHolder()
    /// How many messages this composer sent: each is felt as it goes.
    @State private var sent = 0
    /// The keyboard was asked for as the composer first showed: once a presentation, not each time it shows again (back from a
    /// page pushed over it, a sheet put away), where the person may have put the keyboard down.
    @State private var focused = false
    @Environment(\.look) private var look
    @ScaledMetric(relativeTo: .body) private var row = Look.Size.bar

    /// `send` is given the Markdown to post and what it refers to; the composer is empty after it. `thread` names whose draft the
    /// field holds.
    public init(
        thread: String, facts: ComposerFacts, mentions: MentionSource = .none, references: ReferenceSource = .none, drafts: ComposerDrafts = .none,
        autofocus: Bool = false, send: @escaping (ComposerMessage) -> Void, stop: @escaping () -> Void = {}, @ViewBuilder accessory: () -> Accessory
    ) {
        self.accessory = accessory()
        self.thread = thread
        self.facts = facts
        self.mentions = mentions
        self.references = references
        self.drafts = drafts
        self.autofocus = autofocus
        self.send = send
        self.stop = stop
    }

    private var controller: ComposerController {
        holder.controller
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: Look.Space.xs) {
            // What an `@` offers takes the place of whatever stands over the box (the queued agents) while it is open.
            if let listed {
                AtList(
                    people: listed.people, things: listed.things, row: row, pickMember: { controller.insertMention(id: $0.id, name: $0.name) },
                    pickThing: { controller.insertReference(ComposerReference($0)) }, startSandbox: references.startSandbox
                )
                .padding(.bottom, Look.Space.xs)
                .arrives(.rise)
            } else {
                accessory
            }
            if let notice = facts.notice ?? controller.tooLong {
                Text(notice)
                    .sailText(.small)
                    .foregroundStyle(controller.tooLong == nil ? Color(look.textSecondary) : Color(look.error))
                    .padding(.horizontal, ComposerMetrics.textLead)
            }
            box
        }
        .padding(.horizontal, Look.Space.l)
        .padding(.vertical, Look.Space.s)
        .onChange(of: look, initial: true) { _, look in controller.look = look }
        .onChange(of: row, initial: true) { _, row in controller.setOneLine(row) }
        .onChange(of: thread, initial: true) { _, thread in open(thread) }
        .onChange(of: facts.label, initial: true) { _, words in controller.textView.accessibilityLabel = words }
        .onChange(of: controller.query?.typed, initial: true) { _, typed in references.typing(typed) }
        // A list open as the composer goes is closed, so what it asked for (the thread's artifacts) is let go; and opened again with it.
        .onAppear { references.typing(controller.query?.typed) }
        .onDisappear { references.typing(nil) }
        .onAppear {
            guard autofocus, !focused else { return }
            focused = true
            controller.focusOnceShown()
        }
        .haptic(.sent, trigger: sent)
    }

    private var box: some View {
        let shape = RoundedRectangle(cornerRadius: controller.metrics.corner(at: controller.height))
        return HStack(alignment: .bottom, spacing: 0) {
            ZStack(alignment: .topLeading) {
                ComposerFieldView(controller: controller)
                    .frame(height: controller.height)
                if controller.isBlank {
                    // Centred in the one line the box has at rest, wherever its first line stands.
                    Text(facts.placeholder)
                        .sailText(.body)
                        .foregroundStyle(Color(look.textTertiary))
                        .lineLimit(1)
                        .frame(height: row)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .padding(.leading, ComposerMetrics.textLead)
            Button { controller.typeAt() } label: {
                Image(systemName: "at")
                    .sailSymbol(TouchIcon.composer, weight: .medium)
                    .foregroundStyle(Color(look.textSecondary))
                    .frame(width: Look.Size.bar, height: row)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.dim)
            .tip("Mention or refer")
            .accessibilityIdentifier("composer-mention")
            action
        }
        .background(Color(look.field), in: shape)
        .overlay(shape.stroke(Color(look.separator), lineWidth: Look.hairline))
        .sailDepth(.raised)
    }

    @ViewBuilder
    private var action: some View {
        if facts.canInterrupt, !controller.hasWords {
            Button(action: stop) {
                Image(systemName: "stop.fill")
                    .sailSymbol(.s)
                    .foregroundStyle(Color(look.onInverse))
                    .frame(width: Look.Size.bar, height: row)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.disc(side: TouchIcon.composerDisc))
            .tip("Stop")
            .accessibilityIdentifier("composer-stop")
        } else {
            let ready = facts.canSend(hasWords: controller.hasWords, tooLong: controller.tooLong != nil)
            Button(action: submit) {
                Image(systemName: Symbol.send.rawValue)
                    .sailSymbol(TouchIcon.composer, weight: .semibold)
                    .foregroundStyle(ready ? Color(look.onInverse) : Color(look.textTertiary))
                    .frame(width: Look.Size.bar, height: row)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.disc(side: TouchIcon.composerDisc, ready: ready))
            .disabled(!ready)
            .fades(on: ready)
            .tip("Send")
            .accessibilityHint(ready ? "" : facts.unsendable ?? "")
            .accessibilityIdentifier("composer-send")
        }
    }

    /// The members (a few) and the things the `@` being typed offers, none while it offers nothing.
    private var listed: (people: [MentionCandidate], things: ReferenceList)? {
        guard let query = controller.query else { return nil }
        let people = Array(mentions.candidates(query.typed).prefix(AtListMeasure.members))
        let things = references.list(query.typed, controller.references.count)
        return people.isEmpty && things.isEmpty ? nil : (people, things)
    }

    private func open(_ thread: String) {
        controller.onChange = nil
        controller.onSend = nil
        controller.load(markdown: drafts.load(thread) ?? "", name: { mentions.name($0) })
        controller.onChange = { [drafts, thread] in drafts.save(thread, controller.draft) }
        controller.onSend = { submit() }
    }

    private func submit() {
        // A hardware Return while the list is open picks its first row: a member, else a thing.
        if let listed {
            if let first = listed.people.first {
                controller.insertMention(id: first.id, name: first.name)
                return
            }
            if let first = listed.things.first {
                controller.insertReference(ComposerReference(first))
                return
            }
        }
        guard facts.canSend(hasWords: controller.hasWords, tooLong: controller.tooLong != nil) else { return }
        let message = ComposerMessage(markdown: controller.markdown, refs: controller.references, draft: controller.draft)
        controller.clear()
        send(message)
        sent += 1
    }
}

extension ComposerView where Accessory == EmptyView {
    public init(
        thread: String, facts: ComposerFacts, mentions: MentionSource = .none, references: ReferenceSource = .none, drafts: ComposerDrafts = .none,
        autofocus: Bool = false, send: @escaping (ComposerMessage) -> Void, stop: @escaping () -> Void = {}
    ) {
        self.init(thread: thread, facts: facts, mentions: mentions, references: references, drafts: drafts, autofocus: autofocus, send: send, stop: stop) { EmptyView() }
    }
}

/// Makes the composer's controller when the view first reads it, not when the view's value is made: a parent's body makes this view's
/// value again on every pass, and a controller is a text view.
@MainActor
final class ComposerHolder {
    lazy var controller = ComposerController(look: .light)
}

/// The composer's field: the controller's text view, placed.
private struct ComposerFieldView: UIViewRepresentable {
    let controller: ComposerController

    func makeUIView(context _: Context) -> ComposerTextView {
        controller.textView
    }

    func updateUIView(_: ComposerTextView, context _: Context) {}

    /// As wide as it is offered, however long its words: a text view that is not scrolling asks for the width of its longest line.
    func sizeThatFits(_ proposal: ProposedViewSize, uiView _: ComposerTextView, context _: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 320, height: proposal.height ?? controller.height)
    }
}

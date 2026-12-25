import SailDesign
import SailTouchLook
import SwiftUI

/// A thread's composer: a growing field whose words show as they will read (typing `**strong**`, a backtick's code or `- ` makes the
/// style), an `@` that lists the members to mention above it, the draft kept per thread, Send turned over to ink once there is
/// something to send. At rest it is one line, a capsule on the page's margin; it grows with its words to six lines and is a box then. Return on the software keyboard is a new line; on a hardware keyboard it sends, and Shift Return is a new line.
public struct ComposerView<Accessory: View>: View {
    private let thread: String
    private let facts: ComposerFacts
    private let mentions: MentionSource
    private let drafts: ComposerDrafts
    private let send: (String) -> Void
    private let stop: () -> Void
    private let autofocus: Bool
    private let accessory: Accessory

    @State private var holder = ComposerHolder()
    @Environment(\.look) private var look
    @ScaledMetric(relativeTo: .body) private var row = Look.Size.bar

    /// `send` is given the Markdown to post; the composer is empty after it. `thread` names whose draft the field holds.
    public init(
        thread: String, facts: ComposerFacts, mentions: MentionSource = .none, drafts: ComposerDrafts = .none, autofocus: Bool = false,
        send: @escaping (String) -> Void, stop: @escaping () -> Void = {}, @ViewBuilder accessory: () -> Accessory
    ) {
        self.accessory = accessory()
        self.thread = thread
        self.facts = facts
        self.mentions = mentions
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
            // The members an `@` offers take the place of whatever stands over the box (the queued agents) while it is open.
            if let candidates = listed {
                MentionPicker(candidates: candidates, row: row) { controller.insertMention(id: $0.id, name: $0.name) }
                    .padding(.bottom, Look.Space.xs)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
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
        .task {
            guard autofocus else { return }
            try? await Task.sleep(for: .milliseconds(600))
            controller.focus()
        }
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
            .buttonStyle(.plain)
            .tip("Mention someone")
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
                    .frame(width: TouchIcon.composerDisc, height: TouchIcon.composerDisc)
                    .background(Color(look.inverse), in: Circle())
                    .frame(width: Look.Size.bar, height: row)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .tip("Stop")
            .accessibilityIdentifier("composer-stop")
        } else {
            let ready = facts.canSend(hasWords: controller.hasWords, tooLong: controller.tooLong != nil)
            Button(action: submit) {
                Image(systemName: Symbol.send.rawValue)
                    .sailSymbol(TouchIcon.composer, weight: .semibold)
                    .foregroundStyle(ready ? Color(look.onInverse) : Color(look.textTertiary))
                    .frame(width: TouchIcon.composerDisc, height: TouchIcon.composerDisc)
                    .background(ready ? Color(look.inverse) : Color(look.fillWellStrong), in: Circle())
                    .frame(width: Look.Size.bar, height: row)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!ready)
            .animation(.easeOut(duration: Look.Timing.fade), value: ready)
            .tip("Send")
            .accessibilityHint(ready ? "" : facts.unsendable ?? "")
            .accessibilityIdentifier("composer-send")
        }
    }

    /// The members the `@` being typed offers, none while it offers nothing.
    private var listed: [MentionCandidate]? {
        guard let query = controller.query else { return nil }
        let candidates = mentions.candidates(query.typed)
        return candidates.isEmpty ? nil : candidates
    }

    private func open(_ thread: String) {
        controller.onChange = nil
        controller.onSend = nil
        controller.load(markdown: drafts.load(thread) ?? "", name: { mentions.name($0) })
        controller.onChange = { [drafts, thread] in drafts.save(thread, controller.markdown) }
        controller.onSend = { submit() }
    }

    private func submit() {
        // A hardware Return while the list is open picks the member it highlights, the first.
        if let first = listed?.first {
            controller.insertMention(id: first.id, name: first.name)
            return
        }
        guard facts.canSend(hasWords: controller.hasWords, tooLong: controller.tooLong != nil) else { return }
        let words = controller.markdown
        controller.clear()
        send(words)
    }
}

extension ComposerView where Accessory == EmptyView {
    public init(
        thread: String, facts: ComposerFacts, mentions: MentionSource = .none, drafts: ComposerDrafts = .none, autofocus: Bool = false,
        send: @escaping (String) -> Void, stop: @escaping () -> Void = {}
    ) {
        self.init(thread: thread, facts: facts, mentions: mentions, drafts: drafts, autofocus: autofocus, send: send, stop: stop) { EmptyView() }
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

/// The members an `@` offers, above the composer: a row each, 44 tall, a person's disc or an agent's mark, their name, and Agent
/// for an agent, tallest five rows before it scrolls.
struct MentionPicker: View {
    let candidates: [MentionCandidate]
    let row: Double
    let pick: (MentionCandidate) -> Void
    @Environment(\.look) private var look

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(Array(candidates.enumerated()), id: \.element.id) { index, candidate in
                    Button { pick(candidate) } label: {
                        HStack(spacing: Look.Space.m) {
                            if candidate.agent { AgentMark(name: candidate.name, side: 28) } else { PersonDisc(name: candidate.name, side: 28) }
                            Text(candidate.name)
                                .sailText(.label)
                                .foregroundStyle(Color(look.text))
                                .lineLimit(1)
                            if candidate.agent { Tag(text: "Agent") }
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, Look.Space.m)
                        .frame(height: row)
                        .background(index == 0 ? Color(look.fillChosen) : .clear)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("mention-" + candidate.id)
                    .accessibilityAddTraits(index == 0 ? .isSelected : [])
                }
            }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(height: row * Double(min(candidates.count, 5)))
        .background(Color(look.surfacePop), in: RoundedRectangle(cornerRadius: Look.Corner.box))
        .clipShape(RoundedRectangle(cornerRadius: Look.Corner.box))
        .overlay(RoundedRectangle(cornerRadius: Look.Corner.box).stroke(Color(look.separatorStrong), lineWidth: Look.hairline))
        .accessibilityIdentifier("mention-picker")
    }
}

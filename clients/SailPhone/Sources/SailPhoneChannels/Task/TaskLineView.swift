import SailAPI
import SailDesign
import SailSession
import SailTouchLook
import SwiftUI

/// What the slot under a thread's bar shows of its task: the task's line, which opens its sheet; the thread put on the board or taken
/// off it while that is on its way; or why the server refused it, until the person lets that go. Nothing while the thread is off the
/// board and no such write is under way or failed.
enum TaskSlot: Equatable {
    case line(TaskLineFacts)
    case busy(String)
    case refused(String)

    /// The slot of `thread` as `me` reads it, with where its last write of its task stands, and the board write the thread's menu
    /// sent (`sent`), which alone the slot says busy or refused while the sheet is down.
    init?(thread: ChannelThread?, me: String, outcome: CommandOutcome?, sent: TaskOffer?, said: TaskSaid) {
        if let sent, let outcome {
            switch outcome {
            case .underWay:
                self = .busy(sent.busy)
                return
            case let .refused(words), let .unconfirmed(words):
                self = .refused(words)
                return
            case .made:
                break
            }
        }
        guard let line = TaskLineFacts(thread?.task, me: me, said: said) else { return nil }
        self = .line(line)
    }
}

/// The slot under a thread's bar (``TaskSlot``): one quiet line on the well with the stage's glyph, the stage, then who holds it and whom
/// it waits on, and a chevron, the whole line a button that opens the task's sheet; busy in place while the menu's write is on its way;
/// the server's refusal in the error ink with a close that lets it go.
struct TaskLineView: View {
    let slot: TaskSlot
    let open: () -> Void
    let dismiss: () -> Void
    @Environment(\.look) private var look
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Group {
            switch slot {
            case let .line(line):
                Button(action: open) { lineBody(line) }
                    .buttonStyle(TaskLinePress())
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel([line.lead, line.trail].compactMap(\.self).joined(separator: ", "))
                    .accessibilityHint("Shows the task")
                    .accessibilityAddTraits(.isButton)
                    .accessibilityIdentifier("task-line")
            case let .busy(words):
                HStack(spacing: Look.Space.s) {
                    BusyLabel(words, busy: true, saying: words).sailText(.small).foregroundStyle(Color(look.textSecondary))
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, Look.Space.m)
                .frame(minHeight: TaskLineMeasure.height)
                .background(Color(look.fillWell), in: RoundedRectangle(cornerRadius: Look.Corner.box, style: .continuous))
            case let .refused(words):
                HStack(spacing: Look.Space.s) {
                    Text(words).sailText(.small).foregroundStyle(Color(look.error)).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button(action: dismiss) {
                        Image(systemName: Symbol.close.rawValue).sailSymbol(.s, weight: .semibold).foregroundStyle(Color(look.textSecondary))
                            .frame(width: Look.Size.bar, height: TaskLineMeasure.height)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .tip("Dismiss")
                }
                .padding(.leading, Look.Space.m)
                .frame(minHeight: TaskLineMeasure.height)
                .background(Color(look.fillWell), in: RoundedRectangle(cornerRadius: Look.Corner.box, style: .continuous))
                .accessibilityIdentifier("task-line-refused")
            }
        }
        .padding(.horizontal, Look.Space.l)
        .padding(.bottom, Look.Space.xs)
    }

    private func lineBody(_ line: TaskLineFacts) -> some View {
        HStack(spacing: Look.Space.s) {
            StatusGlyphView(glyph: StatusGlyph(line.stage))
            // One run of text, so at the accessibility sizes it wraps as a sentence does rather than being cut short.
            (Text(line.lead).foregroundStyle(Color(look.text)).fontWeight(.medium) + Text(line.trail.map { " · " + $0 } ?? "").foregroundStyle(Color(look.textSecondary)))
                .sailText(.small)
                .lineLimit(typeSize.isAccessibilitySize ? 3 : 1)
                .padding(.vertical, typeSize.isAccessibilitySize ? Look.Space.xs : 0)
            Spacer(minLength: 0)
            Image(systemName: Symbol.chevronTrailing.rawValue)
                .sailSymbol(.xs, weight: .semibold)
                .foregroundStyle(Color(look.textTertiary))
        }
        .padding(.horizontal, Look.Space.m)
        .frame(minHeight: TaskLineMeasure.height)
        // The well is drawn a small control high; a finger's target reaches the air round it.
        .contentShape(Rectangle().inset(by: -TaskLineMeasure.reach))
    }
}

/// The line on its well, darker while a finger is down.
private struct TaskLinePress: ButtonStyle {
    @Environment(\.look) private var look

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(Color(configuration.isPressed ? look.fillPressed : look.fillWell), in: RoundedRectangle(cornerRadius: Look.Corner.box, style: .continuous))
    }
}

/// The task line's own measure: as tall as a small control, the target a finger's with the air round it.
enum TaskLineMeasure {
    static let height = Look.Size.controlLarge
    static let reach = (Look.Size.bar - Look.Size.controlLarge) / 2
}

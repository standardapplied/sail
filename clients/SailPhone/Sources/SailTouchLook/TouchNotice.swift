import SailDesign
import SwiftUI

/// A form page's notice on the quiet well, the one every form on the phone draws (Knowledge's, a skill's, an agent's, a connector's):
/// someone else's change, told while the person edits, in the small style and the secondary ink; where it is the server's refusal of
/// the whole save (``Tone/refused``), in the error ink. Under the words, where there is one, a line in the body's ink (where the file
/// is now), and the notice's ways on (``NoticeAction``); at its end, where the page lets it go, a close. The words are each form's own.
public struct TouchNotice<Actions: View>: View {
    public enum Tone: Sendable {
        case quiet, refused
    }

    let words: String
    let tone: Tone
    let remedy: String?
    let detail: String?
    let close: (() -> Void)?
    let actions: Actions
    @Environment(\.look) private var look

    public init(_ words: String, tone: Tone = .quiet, remedy: String? = nil, detail: String? = nil, close: (() -> Void)? = nil, @ViewBuilder actions: () -> Actions) {
        self.words = words
        self.tone = tone
        self.remedy = remedy
        self.detail = detail
        self.close = close
        self.actions = actions()
    }

    public var body: some View {
        let acts = Actions.self != EmptyView.self
        HStack(alignment: .firstTextBaseline, spacing: Look.Space.xs) {
            VStack(alignment: .leading, spacing: Look.Space.xs) {
                if tone == .refused {
                    TouchProblem(words, remedy: remedy)
                } else {
                    Text(words)
                        .sailText(.small)
                        .foregroundStyle(Color(look.textSecondary))
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let detail {
                    Text(detail)
                        .sailText(.small.weighted(.medium))
                        .foregroundStyle(Color(look.text))
                        .fixedSize(horizontal: false, vertical: true)
                }
                if acts {
                    HStack(spacing: Look.Space.l) { actions }
                        .buttonStyle(.dim)
                        .frame(minHeight: Look.Size.controlRegular)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, Look.Space.m)
            .padding(.bottom, acts ? Look.Space.xs : Look.Space.m)
            if let close {
                Button(action: close) {
                    Image(Symbol.close)
                        .sailSymbol(.xs, weight: .semibold)
                        .foregroundStyle(Color(look.textTertiary))
                        .frame(minWidth: Look.Size.bar, minHeight: Look.Size.bar)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.dim)
                .tip(Self.dismiss)
                .accessibilityLabel(Self.dismiss)
            }
        }
        .padding(.leading, Look.Space.m)
        .padding(.trailing, close == nil ? Look.Space.m : 0)
        .background(Color(look.fillWell), in: RoundedRectangle(cornerRadius: Look.Corner.box, style: .continuous))
        .accessibilityElement(children: .contain)
    }

    static var dismiss: String {
        "Dismiss"
    }
}

public extension TouchNotice where Actions == EmptyView {
    /// A notice with no way on but its close, where it has one.
    init(_ words: String, tone: Tone = .quiet, remedy: String? = nil, detail: String? = nil, close: (() -> Void)? = nil) {
        self.init(words, tone: tone, remedy: remedy, detail: detail, close: close) { EmptyView() }
    }
}

/// A notice's way on: the first in the body's ink ("See their change"), a quieter one in the secondary ink ("Use theirs").
public struct NoticeAction: View {
    let title: String
    let quiet: Bool
    let action: () -> Void
    @Environment(\.look) private var look

    public init(_ title: String, quiet: Bool = false, action: @escaping () -> Void) {
        self.title = title
        self.quiet = quiet
        self.action = action
    }

    public var body: some View {
        Button(title, action: action)
            .sailText(.small.weighted(quiet ? .medium : .semibold))
            .foregroundStyle(quiet ? Color(look.textSecondary) : Color(look.text))
    }
}

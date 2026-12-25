import SailDesign
import SailTouchLook
import SwiftUI

/// An agent's mark: its letters in the mono face on a person's own quiet fill, in a soft square, so a person's disc and an agent's
/// square tell them apart in a row by their shape alone, with no edge drawn round either.
public struct AgentMark: View {
    let letters: String
    var side = Look.Size.avatar
    @Environment(\.look) private var look
    @ScaledMetric(relativeTo: .body) private var scale = 1.0

    public var body: some View {
        let side = side * scale, mark = look.avatarInitials
        Text(letters)
            .font(Font(TouchFont.mono(.key.weighted(.semibold), size: side * 0.4)))
            .foregroundStyle(Color(mark.ink))
            .frame(width: side, height: side)
            .background(Color(mark.fill ?? look.fillWell), in: RoundedRectangle(cornerRadius: Look.Corner.control))
            .accessibilityHidden(true)
    }

    /// The letters an agent's name gives: its first, then its second in lower case, "Claude Code" as "Cl".
    static func letters(for name: String) -> String {
        let word = name.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? name
        return String(word.prefix(1)).uppercased() + String(word.dropFirst().prefix(1)).lowercased()
    }

    public init(name: String, side: Double = Look.Size.avatar) {
        letters = Self.letters(for: name)
        self.side = side
    }

    /// A mark of letters given whole: a company agent's initials, "CS".
    public init(letters: String, side: Double = Look.Size.avatar) {
        self.letters = letters
        self.side = side
    }

    public init(mark: ProgramMark, side: Double = Look.Size.avatar) {
        switch mark.family {
        case .claudeCode: letters = "Cl"
        case .codex: letters = "Cx"
        case .antigravity: letters = "Ag"
        default: letters = AgentMark.letters(for: mark.said ?? "")
        }
        self.side = side
    }
}

/// A person's disc: their initials on the strong well, in the secondary ink.
public struct PersonDisc: View {
    let name: String
    var side = Look.Size.avatar
    @Environment(\.look) private var look
    @ScaledMetric(relativeTo: .body) private var scale = 1.0

    public init(name: String, side: Double = Look.Size.avatar) {
        self.name = name
        self.side = side
    }

    public var body: some View {
        let side = side * scale, mark = look.avatarInitials
        Text(Self.initials(name))
            .font(Font(TouchFont.sans(.labelStrong, size: side * 0.38)))
            .foregroundStyle(Color(mark.ink))
            .frame(width: side, height: side)
            .background(mark.fill.map { Color($0) } ?? .clear, in: Circle())
            .accessibilityHidden(true)
    }

    public static func initials(_ name: String) -> String {
        String(name.split(whereSeparator: \.isWhitespace).prefix(2).compactMap(\.first)).uppercased()
    }
}

/// A small outlined word after a name: "Agent", a comment's note.
struct Tag: View {
    let text: String
    @Environment(\.look) private var look

    var body: some View {
        Text(text)
            .sailText(MessageRowMeasure.tag)
            .foregroundStyle(Color(look.textSecondary))
            .padding(.horizontal, MessageRowMeasure.tagPadding)
            .frame(minHeight: MessageRowMeasure.tagHeight)
            .overlay(RoundedRectangle(cornerRadius: MessageRowMeasure.tagRadius).stroke(Color(look.separatorStrong), lineWidth: Look.hairline))
    }
}

/// What an agent shows while it works with nothing yet said: a block cursor that breathes, still under Reduce Motion.
struct WorkingCursor: View {
    @Environment(\.look) private var look
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dim = false

    var body: some View {
        RoundedRectangle(cornerRadius: Look.Corner.stateMark)
            .fill(Color(look.textTertiary))
            .frame(width: 8, height: 16)
            .opacity(reduceMotion || !dim ? 1 : Look.breath)
            .animation(reduceMotion ? nil : .easeInOut(duration: Look.Timing.pulse / 1.5).repeatForever(autoreverses: true), value: dim)
            .onAppear { dim = true }
            .accessibilityHidden(true)
    }
}

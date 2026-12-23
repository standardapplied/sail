import SailDesign
import SailTouchLook
import SwiftUI

/// What leads a thread's row, in the drawer and in a channel's list: the flare dot where it needs the person, a state's glyph, the
/// quiet ring of a thread with none, or the pin of a routine's desk.
struct ThreadMarkView: View {
    let mark: ThreadMark
    @Environment(\.look) private var look
    @ScaledMetric(relativeTo: .body) private var scale = 1.0

    var body: some View {
        Group {
            switch mark {
            case .needsYou:
                Circle().fill(Color(look.accent)).frame(width: 10 * scale, height: 10 * scale)
            case let .glyph(glyph):
                StatusGlyphView(glyph: glyph)
            case .idle:
                Circle().stroke(Color(look.separatorStrong), lineWidth: 1.5).frame(width: 12 * scale, height: 12 * scale)
            case .pinned:
                Image(systemName: Symbol.pin.rawValue).font(TouchFont.symbol(points: TouchFont.SymbolSize.m.rawValue * scale)).foregroundStyle(Color(look.textSecondary))
            }
        }
        .frame(width: StatusGlyph.side * scale, height: StatusGlyph.side * scale)
        .accessibilityHidden(true)
    }
}

/// An agent's tag on a sub-thread's row: its two letters in the mono face inside the outline the design draws round every agent.
struct AgentTagView: View {
    let letters: String
    @Environment(\.look) private var look
    @ScaledMetric(relativeTo: .body) private var side = 28.0

    var body: some View {
        Text(letters)
            .sailMono(.key.weighted(.semibold))
            .foregroundStyle(Color(look.text))
            .frame(width: side, height: side)
            .overlay(RoundedRectangle(cornerRadius: Look.Corner.control).stroke(Color(look.text), lineWidth: 1.25))
            .accessibilityHidden(true)
    }
}

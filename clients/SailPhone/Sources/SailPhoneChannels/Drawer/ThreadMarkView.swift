import SailDesign
import SailTouchLook
import SwiftUI

/// What leads a thread's row, in the drawer and in search's results: a state's glyph, the quiet ring of a thread with none or of one
/// that needs the person (whose row says so in words, ``NeedsYouWords``, never a dot), or the pin of an agent's desk.
struct ThreadMarkView: View {
    let mark: ThreadMark
    @Environment(\.look) private var look
    @ScaledMetric(relativeTo: .body) private var scale = 1.0

    var body: some View {
        Group {
            switch mark {
            case let .glyph(glyph):
                StatusGlyphView(glyph: glyph)
            case .idle, .needsYou:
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

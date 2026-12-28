import SailDesign
import SailPhoneShell
import SailTouchLook
import SwiftUI

/// What the shell asks of an editing page (``UnsavedWork``): its page, whether it holds words not saved, and the ask, with the leave
/// the person's Discard goes on with. The knowledge editor and a skill's form are guarded by it alike.
@MainActor
public final class EditWatcher: UnsavedWork {
    public var page = PhoneDestination.home
    public var holds: @MainActor () -> Bool = { false }
    public var ask: @MainActor (_ leave: @escaping @MainActor () -> Void) -> Void = { _ in }
    public var leave: (@MainActor () -> Void)?

    public init() {}

    public var holdsUnsaved: Bool {
        holds()
    }

    public func askToLeave(_ leave: @escaping @MainActor () -> Void) {
        ask(leave)
    }
}

/// Undo or Redo in an editing page's bar, at a bar glyph's size.
public struct EditGlyph: View {
    let symbol: Symbol

    public init(symbol: Symbol) {
        self.symbol = symbol
    }

    public var body: some View {
        Image(systemName: symbol.rawValue)
            .font(TouchFont.symbol(points: BarSymbolShape.square.points, weight: .medium))
            .imageScale(.large)
    }
}

/// An editing page's save at the bar's end: a filled ink circle with a check, a finger's size; busy, the spinner in place of the check;
/// quiet (dimmed, and not pressable) until there is something to save.
public struct SaveDisc: View {
    let busy: Bool
    let ready: Bool
    let identifier: String
    let action: () -> Void
    @Environment(\.look) private var look

    public init(busy: Bool, ready: Bool, identifier: String, action: @escaping () -> Void) {
        self.busy = busy
        self.ready = ready
        self.identifier = identifier
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            ZStack {
                Circle().fill(Color(look.inverse))
                if busy {
                    ProgressView().controlSize(.small).tint(Color(look.onInverse))
                } else {
                    Image(systemName: Symbol.check.rawValue)
                        .sailSymbol(.l, weight: .semibold)
                        .foregroundStyle(Color(look.onInverse))
                }
            }
            .frame(width: Look.Size.bar, height: Look.Size.bar)
            .opacity(ready || busy ? 1 : Look.dim)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .allowsHitTesting(ready && !busy)
        .tip(MarkdownWords.save)
        .accessibilityAddTraits(ready && !busy ? [] : .isStaticText)
        .accessibilityLabel(busy ? MarkdownWords.saving : MarkdownWords.save)
        .accessibilityIdentifier(identifier)
    }
}

import AppKit
import Observation
import SailLook
import SwiftUI

/// The block in a thread's conversation where its agent started sub-threads (``SpawnFacts``, DESIGN-SYSTEM.md section 5,
/// Sub-threads), the kit's parts on the conversation's ground: a card under a hairline edge; its head, the sub-threads' sign and
/// how many it lists and how many run, in `small` `ink-2`; then a row a sub-thread over a hairline: its state's glyph in the
/// glyph's column (kept empty at rest); its title in `label` `ink`, cut at its end; at its end its agent's mark, what it is doing
/// in `small` `ink-3`, Take over for its owner while its agent's turn is open, and Inspect, quiet small buttons. A row not read yet
/// says its title and its agent alone. It is as tall as its rows say (``SpawnMeasure/height(rows:)``) at any width, and is told
/// its facts as they change, keeping its view, so a glyph that turns goes on turning.
@MainActor
public final class SpawnBlock: NSView {
    @Observable
    @MainActor
    fileprivate final class Model {
        var facts: SpawnFacts
        var look: Look
        var rightToLeft = false

        init(facts: SpawnFacts, look: Look) {
            self.facts = facts
            self.look = look
        }
    }

    private let model: Model
    /// Inspect and Take over pressed on a row, with its sub-thread's id.
    public var onInspect: @MainActor (String) -> Void = { _ in }
    public var onTakeOver: @MainActor (String) -> Void = { _ in }

    public var facts: SpawnFacts {
        model.facts
    }

    public var look: Look {
        get { model.look }
        set { if model.look != newValue { model.look = newValue } }
    }

    public init(_ facts: SpawnFacts, look: Look, mono: LabelFont) {
        let model = Model(facts: facts, look: look)
        self.model = model
        super.init(frame: .zero)
        let hosting = NSHostingView(rootView: SpawnBlockView(model: model, mono: MonoFaces(mono)) { [weak self] id, takesOver in
            if takesOver { self?.onTakeOver(id) } else { self?.onInspect(id) }
        })
        hosting.sizingOptions = []
        hosting.autoresizingMask = [.width, .height]
        hosting.frame = bounds
        addSubview(hosting)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override public var userInterfaceLayoutDirection: NSUserInterfaceLayoutDirection {
        didSet { model.rightToLeft = userInterfaceLayoutDirection == .rightToLeft }
    }

    /// Its rows as they stand now.
    public func show(_ facts: SpawnFacts) {
        if model.facts != facts { model.facts = facts }
    }

    /// How tall it is, at any width.
    public var height: Double {
        SpawnMeasure.height(rows: model.facts.rows.count)
    }
}

/// The accessibility identifiers the drive finds the block's parts by.
public enum SpawnIDs {
    public static let head = "thread.spawn.head"

    public static func row(_ id: String) -> String {
        "thread.spawn.\(id)"
    }

    public static func inspect(_ id: String) -> String {
        "thread.spawn.inspect.\(id)"
    }

    public static func takeOver(_ id: String) -> String {
        "thread.spawn.takeOver.\(id)"
    }
}

private struct SpawnBlockView: View {
    let model: SpawnBlock.Model
    let mono: MonoFaces
    /// A row's button pressed: its sub-thread, and whether it was Take over.
    let press: (String, Bool) -> Void

    var body: some View {
        let look = model.look
        VStack(spacing: 0) {
            HStack(spacing: SpawnMeasure.glyphGap) {
                Kit.Icon(.symbol(.subThreads), side: SpawnMeasure.glyph).foregroundStyle(Color(look.textTertiary)).accessibilityHidden(true)
                Text(model.facts.head).font(.interface(.small)).foregroundStyle(Color(look.textSecondary)).lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier(SpawnIDs.head)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, SpawnMeasure.padding)
            .frame(height: SpawnMeasure.row)
            ForEach(model.facts.rows) { row in
                Hairline(.across)
                SpawnRowView(row: row, press: press)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .overlay { RoundedRectangle(cornerRadius: SpawnMeasure.radius).strokeBorder(Color(look.separator), lineWidth: Look.hairline) }
        .clipShape(RoundedRectangle(cornerRadius: SpawnMeasure.radius))
        .environment(\.look, look)
        .environment(\.mono, mono)
        .environment(\.layoutDirection, model.rightToLeft ? .rightToLeft : .leftToRight)
    }
}

private struct SpawnRowView: View {
    let row: SpawnFacts.Row
    let press: (String, Bool) -> Void
    @Environment(\.look) private var look

    var body: some View {
        HStack(spacing: SpawnMeasure.gap) {
            HStack(spacing: SpawnMeasure.glyphGap) {
                Group {
                    if let status = row.status { Kit.StatusGlyph(status.glyph, said: status.said) } else { Color.clear }
                }
                .frame(width: SpawnMeasure.glyph, height: SpawnMeasure.glyph)
                Kit.CutText(row.title, font: .interface(.label), ink: look.text)
            }
            if let agent = row.agent {
                Kit.Icon(.line(agent.icon), side: SpawnMeasure.glyph, even: true).foregroundStyle(Color(look.textTertiary)).tip(agent.said).accessibilityHidden(true)
            }
            if !row.said.isEmpty {
                Text(row.said).font(.interface(.small)).foregroundStyle(Color(look.textTertiary)).lineLimit(1).fixedSize()
            }
            if !row.pending {
                HStack(spacing: SpawnMeasure.buttonGap) {
                    if row.takesOver {
                        Kit.Button(SubThreadWords.takeOver, kind: .quiet, size: .small) { press(row.id, true) }
                            .accessibilityIdentifier(SpawnIDs.takeOver(row.id))
                    }
                    Kit.Button(SubThreadWords.inspect, kind: .quiet, size: .small) { press(row.id, false) }
                        .accessibilityIdentifier(SpawnIDs.inspect(row.id))
                }
                .fixedSize()
            }
        }
        .padding(.leading, SpawnMeasure.padding)
        .padding(.trailing, row.pending ? SpawnMeasure.padding : SpawnMeasure.buttonEnd)
        .frame(height: SpawnMeasure.row)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(row.voiced)
        .accessibilityIdentifier(SpawnIDs.row(row.id))
    }
}

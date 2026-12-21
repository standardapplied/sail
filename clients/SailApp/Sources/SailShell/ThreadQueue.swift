import AppKit
import Observation
import SailControls
import SailDesign
import SailLook
import SwiftUI

/// The agents that wait behind a thread's open turn, over its composer (DESIGN-SYSTEM.md section 5, Composer, "Queue row"), the
/// kit's: a row for each (``ThreadQueueRow``), in the order they will run, the first saying who is next and the start of the
/// message it will answer. A row is 36 tall in a dashed `line-3` hairline: the queued glyph, its words in `label` cut at their
/// end, and, for a person who directs that agent, `Run now` and `Remove`, quiet small buttons. While one of them is under way its
/// button turns and says so and both are off; what became of one that failed is said under the row's words as an inline error.
/// A row changes at once, with no motion: its button's words and what failed under it are what happened, not a transition.
/// Hosted in the thread's pane, which lays it in the conversation's column between the conversation and the composer
/// (``height(_:)``) and hides it, taking no room, while no agent is queued.
@MainActor
package final class ThreadQueueBar: NSView {
    @Observable
    @MainActor
    fileprivate final class Model {
        var rows: [ThreadQueueRow] = []
        var look: Look
        var rightToLeft = false

        init(look: Look) {
            self.look = look
        }
    }

    private let model: Model
    private let hosting: NSHostingView<ThreadQueueView>

    /// The agents that wait. The pane that lays it hides it while there are none.
    package var rows: [ThreadQueueRow] {
        get { model.rows }
        set { if model.rows != newValue { model.rows = newValue } }
    }

    package var look: Look {
        get { model.look }
        set { if model.look != newValue { model.look = newValue } }
    }

    /// A row's button pressed: what it asks, and of which agent.
    package var onAsk: @MainActor (QueueOffer, String) -> Void = { _, _ in }

    override package var userInterfaceLayoutDirection: NSUserInterfaceLayoutDirection {
        didSet { model.rightToLeft = userInterfaceLayoutDirection == .rightToLeft }
    }

    package init(look: Look, mono: LabelFont) {
        let model = Model(look: look)
        self.model = model
        hosting = NSHostingView(rootView: ThreadQueueView(model: model, mono: MonoFaces(mono), ask: { _, _ in }))
        super.init(frame: .zero)
        hosting.sizingOptions = []
        hosting.rootView = ThreadQueueView(model: model, mono: MonoFaces(mono)) { [weak self] offer, agent in self?.onAsk(offer, agent) }
        hosting.translatesAutoresizingMaskIntoConstraints = false
        addSubview(hosting)
        NSLayoutConstraint.activate([
            hosting.leadingAnchor.constraint(equalTo: leadingAnchor), hosting.trailingAnchor.constraint(equalTo: trailingAnchor),
            hosting.topAnchor.constraint(equalTo: topAnchor), hosting.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        isHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    /// How tall it stands `width` wide: its rows, each with what failed under its words on as many lines as that takes, a
    /// cluster's gap between two, and the room under the last over the composer; nothing while no agent waits.
    package func height(_ width: Double) -> Double {
        guard !rows.isEmpty else { return 0 }
        let tall = rows.map { Self.height(of: $0, width: width) }.reduce(0, +)
        return tall + Double(rows.count - 1) * ThreadQueueMeasure.between + ThreadQueueMeasure.foot
    }

    /// A row's height `width` wide: its 36, and under it what failed, wrapped in the words' column, a row's gap over its foot.
    static func height(of row: ThreadQueueRow, width: Double) -> Double {
        guard let failed = row.failed else { return ThreadQueueMeasure.row }
        let room = max(1, width - 2 * ThreadQueueMeasure.padding - ThreadQueueMeasure.glyph - ThreadQueueMeasure.glyphGap - FieldSize.errorMark - FieldSize.gap)
        let words = NSAttributedString(string: failed, attributes: [.font: NSFont.interface(ThreadQueueMeasure.failed)])
        let bounds = words.boundingRect(with: NSSize(width: room, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading])
        let lines = max(1, (Double(bounds.height) / ThreadQueueMeasure.failed.lineHeight).rounded(.up))
        return ThreadQueueMeasure.row + lines * ThreadQueueMeasure.failed.lineHeight + ThreadQueueMeasure.failedFoot
    }
}

/// The accessibility identifiers the drive finds a queued agent's row and its buttons by.
package enum QueueIDs {
    package static func row(_ agent: String) -> String {
        "thread.queue.\(agent)"
    }

    package static func button(_ offer: QueueOffer, _ agent: String) -> String {
        "thread.queue.\(agent).\(offer.rawValue)"
    }
}

private struct ThreadQueueView: View {
    fileprivate let model: ThreadQueueBar.Model
    let mono: MonoFaces
    let ask: (QueueOffer, String) -> Void

    var body: some View {
        VStack(spacing: ThreadQueueMeasure.between) {
            ForEach(model.rows) { row in
                QueueRowView(row: row) { ask($0, row.agent) }
            }
        }
        .padding(.bottom, ThreadQueueMeasure.foot)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .transaction { $0.animation = nil }
        .environment(\.look, model.look)
        .environment(\.mono, mono)
        .environment(\.layoutDirection, model.rightToLeft ? .rightToLeft : .leftToRight)
    }
}

private struct QueueRowView: View {
    let row: ThreadQueueRow
    let ask: (QueueOffer) -> Void
    @Environment(\.look) private var look

    var body: some View {
        let box = RoundedRectangle(cornerRadius: ThreadQueueMeasure.radius)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                Kit.StatusGlyph(.waiting, said: ThreadWords.queued)
                Text(row.words)
                    .font(.interface(ThreadQueueMeasure.words))
                    .foregroundStyle(Color(look.text))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .padding(.leading, ThreadQueueMeasure.glyphGap)
                    .accessibilityLabel(row.said)
                    .accessibilityIdentifier(QueueIDs.row(row.agent))
                Spacer(minLength: ThreadQueueMeasure.glyphGap)
                HStack(spacing: ThreadQueueMeasure.buttonGap) {
                    ForEach(row.offers, id: \.self) { offer in
                        let busy = row.underWay == offer
                        Kit.Button(busy ? offer.underWay : offer.title, kind: .quiet, size: .small, busy: busy) { ask(offer) }
                            .disabled(!row.free || row.underWay != nil)
                            .accessibilityIdentifier(QueueIDs.button(offer, row.agent))
                            .id(busy)
                    }
                }
            }
            .frame(height: ThreadQueueMeasure.row)
            if let failed = row.failed {
                Kit.InlineError(failed)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, ThreadQueueMeasure.glyph + ThreadQueueMeasure.glyphGap)
                    .padding(.bottom, ThreadQueueMeasure.failedFoot)
                    .accessibilityHidden(true)
            }
        }
        .padding(.leading, ThreadQueueMeasure.padding)
        .padding(.trailing, row.offers.isEmpty ? ThreadQueueMeasure.padding : ThreadQueueMeasure.buttonsEnd)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(box.strokeBorder(Color(look.separatorDashed), style: StrokeStyle(lineWidth: Look.hairline, dash: ThreadQueueMeasure.dash.map { CGFloat($0) })))
    }
}

import AppKit
import SailAPI
import SailControls
import SailLook

extension WorkspacesModel {
    /// Whether workspace `name` is a thread's own computer: the server keeps names starting `t-` for those alone, and starts a
    /// stopped one only from its thread.
    static func isThreadComputer(_ name: String) -> Bool {
        name.hasPrefix("t-")
    }

    /// Whether `line` is a thread's computer that is not running, which its thread alone starts: one its title names (its owner's
    /// row) or whose name is kept for threads' computers (anyone's).
    static func startsElsewhere(_ line: Line) -> Bool {
        (line.title != nil || isThreadComputer(line.name)) && line.state != .known(.running)
    }

    /// What a row of `line` offers: all its menu, but what would start a thread's computer that is not running (Start, Start and
    /// Open, a session started in it), which its thread alone starts.
    static func offered(_ line: Line) -> [Entry] {
        guard startsElsewhere(line) else { return line.menu }
        return line.menu.filter { entry in
            switch entry {
            case .start, .startAndOpen, .startLast, .newSession: false
            case .open, .copyName, .stop, .delete: true
            }
        }
    }
}

/// A workspace row's words as the approved list sets them: the name in 14 medium (a thread's
/// computer's thread's title, its instance under it naming it) over its instance in `code`, in a column that takes what is left; the state in words in a 112 pt column, only when
/// it is not running; and a 104 pt
/// column with someone else's initial and handle, or on the person's own how many of their sessions
/// run in it ("2 sessions"). Narrow, as under a 720 pt card, it drops the owner's column, says whose
/// the workspace is in place of its instance, and its sessions after it.
@MainActor
final class WorkspaceLine: NSStackView {
    static let stateColumn = 112.0, ownerColumn = 104.0
    /// Rows' words made, ever: a redraw makes them only for the rows it makes, never for every row.
    private(set) static var made = 0

    let title: NSTextField
    let place: NSTextField
    /// The state where the row says it: a workspace's in words, crimson when failed, and none while
    /// it runs; one of this Mac's shells' as the panel's square and words.
    let stated: NSView?
    /// The owner's column; nil when narrow.
    let whose: NSView?
    /// The owner's handle in full, on hover, while cut.
    let ownerTip: Tooltip?
    /// A shell's state in full on hover, while cut; nil for a workspace's words.
    let saidTip: Tooltip?

    convenience init(_ line: WorkspacesModel.Line, narrow: Bool, look: Look, mono: LabelFont) {
        let theirs = narrow ? line.owner.map { WorkspaceLine.whose($0) } : nil
        let below = ([theirs ?? line.instance] + [narrow ? line.sessionsSaid : nil].compactMap { $0 }).joined(separator: " · ")
        let owned = narrow ? nil : line.owner.map { WorkspaceLine.owner($0, look: look) }
        let counted = narrow ? nil : line.sessionsSaid.map { WorkspaceLine.secondary($0, look: look) }
        self.init(
            line.named, below: below, cut: theirs == nil ? .byTruncatingMiddle : .byTruncatingTail, state: WorkspaceLine.state(line), whose: owned?.view ?? counted,
            ownerTip: owned?.tip, narrow: narrow, look: look, mono: mono
        )
    }

    /// A row of `name` over `below` in mono (cut as `cut` says; none when empty), `state` in words,
    /// and `whose` in the owner's column, `whoseWidth` wide, while wide: a workspace's; or, with
    /// `said`, one of this Mac's shells, its state the panel's square and `said`.
    init(
        _ name: String, below: String, cut: NSLineBreakMode, state: RunState, said: String? = nil, saidWidth: Double = WorkspaceLine.stateColumn, whose column: NSView?,
        whoseWidth: Double = WorkspaceLine.ownerColumn,
        ownerTip: Tooltip?, narrow: Bool, look: Look, mono: LabelFont
    ) {
        Self.made += 1
        title = NSTextField(labelWithAttributedString: Self.name(name, strong: false, look: look))
        place = NSTextField(labelWithAttributedString: NSAttributedString(string: below, attributes: [
            .font: mono.font(.code) as NSFont, .foregroundColor: NSColor(look.textTertiary),
        ]).cut(cut))
        let shell = said.map { Self.stated(state, $0, look: look) }
        saidTip = shell?.tip
        stated = shell?.view ?? state.words(.label, look: look).map(NSTextField.init(labelWithAttributedString:))
        self.ownerTip = ownerTip
        whose = narrow ? nil : Self.column(column, width: whoseWidth)
        super.init(frame: .zero)
        for (label, words) in [(title, name), (place, below)] {
            label.lineBreakMode = .byTruncatingTail
            label.maximumNumberOfLines = 1
            label.setContentCompressionResistancePriority(Self.cutShort, for: .horizontal)
            label.tipWhenCut(words)
        }
        place.isHidden = below.isEmpty
        let words = NSStackView(views: [title, place])
        words.orientation = .vertical
        words.alignment = .leading
        words.spacing = Look.Space.xs
        words.setHuggingPriority(.defaultLow, for: .horizontal)
        stated?.setContentHuggingPriority(.required, for: .horizontal)
        let shown: [NSView] = narrow ? [words, stated].compactMap { $0 } : [words, Self.column(stated, width: saidWidth), whose].compactMap { $0 }
        distribution = .fill
        setHuggingPriority(.defaultLow, for: .horizontal)
        for view in shown {
            addArrangedSubview(view)
        }
        spacing = narrow ? Look.Space.s : 0
        alignment = .centerY
    }

    /// Below the stacks' own priorities, so a long name is cut short inside its column; stacks that
    /// clip instead let their words run under the state.
    static let cutShort = NSLayoutConstraint.Priority(NSLayoutConstraint.Priority.defaultLow.rawValue - 50)

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    /// The state a row shows: Creating only for the create under way here; each state the server
    /// sends by its own word, and Unknown for one this app does not know.
    static func state(_ line: WorkspacesModel.Line) -> RunState {
        line.creating ? .creating : RunState.of(line.state, busy: line.busy)
    }

    /// Whose a row is in its owner's 104 pt column ("ana", "inactive", "no one"): an owner whose
    /// account is not active is said in a word that fits it.
    nonisolated static func said(_ owner: WorkspacesModel.Owner) -> String {
        switch owner {
        case let .person(handle): handle
        case .inactive: "inactive"
        case .nobody: "no one"
        }
    }

    /// Whose a row is under its name when narrow, where there is room ("ana's", "an inactive
    /// account's", "no one's").
    nonisolated static func whose(_ owner: WorkspacesModel.Owner) -> String {
        switch owner {
        case let .person(handle): handle + "'s"
        case .inactive: "an inactive account's"
        case .nobody: "no one's"
        }
    }



    /// A column `width` wide holding `view` at its start, never past its end.
    private static func column(_ view: NSView?, width: Double) -> NSView {
        let column = NSView()
        column.widthAnchor.constraint(equalToConstant: width).isActive = true
        guard let view else { return column }
        view.translatesAutoresizingMaskIntoConstraints = false
        column.addSubview(view)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: column.leadingAnchor), view.trailingAnchor.constraint(lessThanOrEqualTo: column.trailingAnchor),
            view.centerYAnchor.constraint(equalTo: column.centerYAnchor), column.heightAnchor.constraint(greaterThanOrEqualTo: view.heightAnchor),
        ])
        return column
    }

    /// The actions column a list of these rows keeps clear at its end: `buttons`, the widest a row
    /// shows, side by side a cluster's gap apart, and the design system's 8 pt between the row's
    /// words and them, as the narrow frame's row sets its columns apart.
    static func actionsColumn(_ buttons: [SailButton]) -> Double {
        let boxes = buttons.map { Double($0.alignmentRect(forFrame: NSRect(origin: .zero, size: $0.fittingSize)).width) }
        return (boxes.reduce(0, +) + Double(max(buttons.count - 1, 0)) * RowStyle.actionGap + Look.Space.s).rounded(.up)
    }

    /// How wide a state said as `words` is drawn whole: the square, its gap and the words.
    static func saidWidth(_ words: String, look: Look) -> Double {
        (StateMarkPaint.side + SidebarRowCell.squareGap + Double(stateWords(words, look: look).intrinsicContentSize.width)).rounded(.up)
    }

    /// A state as the left panel's square says it, with `words` after it ("Running"), cut at their
    /// end where the column is narrower, in full on its tooltip.
    private static func stated(_ state: RunState, _ words: String, look: Look) -> (view: NSView, tip: Tooltip?) {
        let square = StateMark()
        square.paint(state, look: look)
        square.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([square.widthAnchor.constraint(equalToConstant: StateMarkPaint.side), square.heightAnchor.constraint(equalToConstant: StateMarkPaint.side)])
        let label = stateWords(words, look: look)
        label.tipWhenCut(words)
        let row = NSStackView(views: [square, label])
        row.spacing = SidebarRowCell.squareGap
        row.alignment = .centerY
        return (row, label.tooltip)
    }

    /// A state's words, secondary, their figures all one width, so every exit and time of as many
    /// figures is drawn as wide as the column was set for.
    private static func stateWords(_ words: String, look: Look) -> NSTextField {
        let label = NSTextField(labelWithAttributedString: NSAttributedString(string: words, attributes: [
            .font: NSFont.digits(.label), .foregroundColor: NSColor(look.textSecondary),
        ]).cut(.byTruncatingTail))
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
        return label
    }

    /// Words in the owner's column, as a person's handle is set there.
    static func secondary(_ words: String, look: Look) -> NSTextField {
        let label = NSTextField(labelWithAttributedString: NSAttributedString(string: words, attributes: [
            .font: NSFont.interface(.label), .foregroundColor: NSColor(look.textSecondary),
        ]))
        label.maximumNumberOfLines = 1
        return label
    }

    /// The owner's column: a person's initial and handle, cut at its end in the column, in full on
    /// hover; an inactive account or no one in the tertiary ink, with no initial.
    private static func owner(_ owner: WorkspacesModel.Owner, look: Look) -> (view: NSView, tip: Tooltip?) {
        let person: String? = switch owner {
        case let .person(handle): handle
        case .inactive, .nobody: nil
        }
        let name = NSTextField(labelWithAttributedString: NSAttributedString(string: said(owner), attributes: [
            .font: NSFont.interface(.label), .foregroundColor: NSColor(person == nil ? look.textTertiary : look.textSecondary),
        ]).cut(.byTruncatingTail))
        name.lineBreakMode = .byTruncatingTail
        name.maximumNumberOfLines = 1
        name.setContentCompressionResistancePriority(cutShort, for: .horizontal)
        name.tipWhenCut(said(owner))
        var views: [NSView] = person.map { [Initial($0, look: look)] } ?? []
        views.append(name)
        let row = NSStackView(views: views)
        row.spacing = Look.Space.s
        row.alignment = .centerY
        row.setClippingResistancePriority(.defaultLow, for: .horizontal)
        return (row, name.tooltip)
    }
}

extension WorkspaceLine: MarkedRow {
    /// The name in the body size, at full weight while the row is chosen or under the pointer.
    static func name(_ name: String, strong: Bool, look: Look) -> NSAttributedString {
        NSAttributedString(string: name, attributes: [
            .font: NSFont.interface(.body.weighted(strong ? .semibold : .medium)), .foregroundColor: NSColor(look.text),
        ]).cut(.byTruncatingTail)
    }

    package func mark(chosen _: Bool, strong: Bool, offers _: Bool) {
        let wanted = NSFont.interface(.body.weighted(strong ? .semibold : .medium))
        guard let font = title.attributedStringValue.attribute(.font, at: 0, effectiveRange: nil) as? NSFont,
              font != wanted,
              let ink = title.attributedStringValue.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
        else { return }
        title.attributedStringValue = NSAttributedString(string: title.stringValue, attributes: [.font: wanted, .foregroundColor: ink])
            .cut(.byTruncatingTail)
    }
}

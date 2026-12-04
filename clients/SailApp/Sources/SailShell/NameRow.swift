import AppKit
import SailControls
import SailFiles
import SailLook
import SailTerminalWire

/// The inline name field open in the tree: a new file or folder in `folder`, or a rename of the
/// entry at `renaming` in its folder; `asked` the id of the request sent for its name while
/// unanswered, and `refusal` the sentence under the field.
struct Naming: Equatable {
    enum Kind: Equatable {
        case file, folder
        case rename(FileName)
    }

    let kind: Kind
    let folder: FileName
    var asked: Int32?
    var refusal: String?

    /// The entry a rename renames; nil for a new one.
    var renaming: FileName? {
        if case let .rename(path) = kind { path } else { nil }
    }

    /// Its row's id: a rename's is its entry's own, a new one's a key no path has.
    var id: String {
        renaming?.key ?? "\u{0}new\u{0}" + folder.key
    }

    /// What VoiceOver calls its field.
    var voice: String {
        switch kind {
        case .file: "New file name"
        case .folder: "New folder name"
        case .rename: "New name"
        }
    }
}

/// The inline name field of New File, New Folder and Rename in its row's own place, as the mockup's
/// `.renf`: the box where the name starts, 22 pt, the name's 13 pt, and a refusal as its sentence
/// under it. The box and its edge stand whole inside the row, `margin` in from its top, bottom and
/// end: the 22 pt box in the tree's 24 pt row. ⏎ commits and Esc cancels; every other key is the
/// field's. VoiceOver calls the field `voice`.
@MainActor
final class NameRow: NSView, NSTextFieldDelegate {
    static let margin = Look.hairline

    let field: SailTextField
    private let depth: Int
    /// Its height as ``height(in:)`` last measured it.
    private var measured = RowStyle.tree.height
    var onCommit: @MainActor () -> Void = {}
    var onCancel: @MainActor () -> Void = {}
    var onEdit: @MainActor () -> Void = {}

    init(name: String, voice: String, depth: Int, direction: NSUserInterfaceLayoutDirection, look: Look, mono: LabelFont) {
        field = SailTextField(label: nil, placeholder: "", size: .row, look: look, mono: mono)
        field.field.setAccessibilityLabel(voice)
        self.depth = depth
        super.init(frame: .zero)
        userInterfaceLayoutDirection = direction
        field.userInterfaceLayoutDirection = direction
        field.field.stringValue = name
        field.field.delegate = self
        addSubview(field)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override var isFlipped: Bool {
        true
    }

    var text: String {
        field.field.stringValue
    }

    var refusal: String? {
        get { field.error }
        set { if field.error != newValue { field.error = newValue; needsLayout = true } }
    }

    /// Where the box starts: where the row's name does.
    private var start: Double {
        Double(depth) * RowStyle.indent + TreeRowCell.slot + TreeRowCell.gap
    }

    /// The box's width in a row `width` wide: from where the name starts to the margin before the
    /// row's end.
    private func boxWidth(in width: Double) -> Double {
        max(width - start - Self.margin, 0)
    }

    /// Its height in a row whose content is `room` wide: the box, or the box and its sentence
    /// wrapped in that width, with the margin above and below. Measured where its row is made
    /// and only read (``intrinsicContentSize``) while a list lays it out: ``layout()`` is the one
    /// place its field is sized, so measuring moves nothing and asks for no pass.
    func height(in room: Double) -> Double {
        measured = max(RowStyle.tree.height, field.height(forWidth: boxWidth(in: room) + 2 * Look.controlRoom) + 2 * Self.margin)
        return measured
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: measured)
    }

    var holdsKeys: Bool {
        (window?.firstResponder as? NSTextView)?.delegate === field.field
    }

    /// What of its name is chosen while it holds the keys (none of it: the caret's place), nil
    /// while it does not.
    var chosen: NSRange? {
        get { holdsKeys ? field.field.currentEditor()?.selectedRange : nil }
        set { if let newValue { field.field.currentEditor()?.choose(newValue) } }
    }

    /// The keys in the field, its name chosen: up to its extension when it opens on a file's name,
    /// all of it when refused, so the next keys replace it.
    func focus(stem: Bool) {
        guard let window, window.makeFirstResponder(field.field), let editor = field.field.currentEditor() else { return }
        let name = text as NSString, dot = name.range(of: ".", options: .backwards)
        editor.selectedRange = NSRange(location: 0, length: stem && dot.location != NSNotFound && dot.location > 0 ? dot.location : name.length)
    }

    override func layout() {
        super.layout()
        LayoutPasses.ran(in: self)
        let width = boxWidth(in: Double(bounds.width)), x = userInterfaceLayoutDirection == .rightToLeft ? Self.margin : start
        let frame = NSRect(
            x: x - Look.controlRoom, y: Self.margin - Look.controlRoom, width: width + 2 * Look.controlRoom, height: Double(field.intrinsicContentSize.height) + 2 * Look.controlRoom
        )
        if field.frame != frame { field.frame = frame }
    }

    func control(_: NSControl, textView _: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)): onCommit()
        case #selector(NSResponder.cancelOperation(_:)): onCancel()
        default: return false
        }
        return true
    }

    func controlTextDidChange(_: Notification) {
        onEdit()
    }
}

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
/// under it. Its focus ring stands whole inside the row on every side, so the row is the ring's
/// width taller on each side of the box than the box (28 pt) while the field shows, and the box
/// ends the ring's width before the row does. ⏎ commits and Esc cancels; every other key is the
/// field's. VoiceOver calls the field `voice`.
@MainActor
final class NameRow: NSView, NSTextFieldDelegate {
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

    /// The box's width in a row `width` wide: from where the name starts to the ring's width
    /// before the row's end.
    private func boxWidth(in width: Double) -> Double {
        max(width - start - Halo.width, 0)
    }

    /// Its height in a row whose content is `room` wide: the box, or the box and its sentence
    /// wrapped in that width, with the ring's width above and below. Measured where its row is made,
    /// never inside a layout pass: measuring sizes the field, so a list reading its height while
    /// laying it out (``intrinsicContentSize``) reads only this measure, or each pass would size the
    /// field again and ask AppKit for another, until AppKit ends the app.
    func height(in room: Double) -> Double {
        let width = boxWidth(in: room) + 2 * Look.haloRoom
        if Double(field.frame.width) != width { field.setFrameSize(NSSize(width: width, height: Double(field.frame.height))) }
        measured = max(RowStyle.tree.height, Double(field.intrinsicContentSize.height) + 2 * Halo.width)
        return measured
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: measured)
    }

    var holdsKeys: Bool {
        (window?.firstResponder as? NSTextView)?.delegate === field.field
    }

    /// The keys in the field, its name chosen: up to its extension when it opens on a file's name,
    /// all of it when refused, so the next keys replace it.
    func focus(stem: Bool) {
        guard let window, window.makeFirstResponder(field.field), let editor = field.field.currentEditor() else { return }
        let name = text as NSString, dot = name.range(of: ".", options: .backwards)
        editor.selectedRange = NSRange(location: 0, length: stem && dot.location != NSNotFound && dot.location > 0 ? dot.location : name.length)
    }

    /// How many times it was laid out: what the drive reads to see its row settle once it shows.
    private(set) var layouts = 0

    override func layout() {
        super.layout()
        layouts += 1
        let width = boxWidth(in: Double(bounds.width)), x = userInterfaceLayoutDirection == .rightToLeft ? Halo.width : start
        field.frame = NSRect(x: x - Look.haloRoom, y: Halo.width - Look.haloRoom, width: width + 2 * Look.haloRoom, height: Double(field.intrinsicContentSize.height) + 2 * Look.haloRoom)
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

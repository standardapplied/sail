import AppKit
import SailChat
import SailControls
import SailFiles
import SailLook
import SailSurface

/// Files, folders and images dropped on a chat or pasted into its box with ⌘V: each becomes a chip
/// in the box (`ChatConversation.attach`), uploaded at once, and goes with the next message. A file
/// is never typed as its path. The pane and its box's field both take the drag, the field passing a
/// drag of files to the pane and keeping a drag of text; while one is over either, the box wears
/// the accent's 1 pt edge. A chat that ended is no target, and the tab's strip says why.
extension ChatPane {
    /// What a drag or the pasteboard may hold that a chat attaches.
    static let attachable: [NSPasteboard.PasteboardType] = [.fileURL, .png, .tiff]

    func takeFiles() {
        registerForDraggedTypes(Self.attachable)
        composer.onDrag = { [weak self] board in self?.drag(over: board) ?? [] }
        composer.onDropped = { [weak self] board in self?.drop(board) ?? false }
        composer.onPaste = { [weak self] board in self?.paste(board) ?? false }
        composer.attached.onRemove = { [conversation] id in conversation.attachments?.remove(id) }
        composer.attached.onAgain = { [conversation] id in conversation.attachments?.tryAgain(id) }
    }

    /// What of `board` the chat attaches: `dropped`, its files alone whatever else its writer
    /// listed; else what its writer listed first, files or an image. Nil for text, which is typed.
    func attachment(on board: NSPasteboard, dropped: Bool) -> PasteContent? {
        let files = board.filePaths.map { PastedFile(path: $0, size: 0) }
        let content = PasteContent.classify(types: dropped && !files.isEmpty ? [.files(files)] : board.flavors(files, images: true), place: .remote)
        switch content {
        case .upload, .image, .refused: return content
        case .text, .plainText, .paths, .nothing: return nil
        }
    }

    /// A drag holding `board` is over the pane or its box, or (nil) no longer: what it would attach
    /// is copied, and the box's edge says so while it is over.
    func drag(over board: NSPasteboard?) -> NSDragOperation {
        composer.over = !composer.closed && board.flatMap { attachment(on: $0, dropped: true) } != nil
        return composer.over ? .copy : []
    }

    /// A drag of what a chat attaches came over a chat that ended: the strip says why it is no
    /// target, once as the drag comes.
    func entered(_ board: NSPasteboard) -> NSDragOperation {
        if composer.closed, attachment(on: board, dropped: true) != nil { onRefused(ChatWords.attachEnded) }
        return drag(over: board)
    }

    /// What was dropped is attached; false for what a chat does not attach.
    func drop(_ board: NSPasteboard) -> Bool {
        defer { composer.over = false }
        guard composer.over, let content = attachment(on: board, dropped: true) else { return false }
        attach(content, from: board)
        return true
    }

    /// ⌘V: files or an image are attached; false for text, which the field pastes.
    func paste(_ board: NSPasteboard) -> Bool {
        guard let content = attachment(on: board, dropped: false) else { return false }
        attach(content, from: board)
        return true
    }

    private func attach(_ content: PasteContent, from board: NSPasteboard) {
        switch content {
        case let .upload(files): attach(files.map(\.path))
        case .image: PastedImage.written(from: board).map { attach([$0]) } ?? onRefused(TerminalPane.unreadable)
        default: onRefused(ChatWords.tooManyFiles)
        }
    }

    /// The items of this Mac at `sources` become chips; why not, said in the tab's strip.
    func attach(_ sources: [String]) {
        attaching = Task { [weak self] in
            guard let self, let refused = await conversation.attach(sources, following: readers) else { return }
            onRefused(refused)
        }
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        entered(sender.draggingPasteboard)
    }

    override func draggingUpdated(_: any NSDraggingInfo) -> NSDragOperation {
        composer.over ? .copy : []
    }

    override func draggingExited(_: (any NSDraggingInfo)?) {
        _ = drag(over: nil)
    }

    override func draggingEnded(_: any NSDraggingInfo) {
        _ = drag(over: nil)
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        drop(sender.draggingPasteboard)
    }
}

/// The field's part of the chat's drop target. An NSTextView takes a drag of files itself, as the
/// text of their paths: a drag the chat attaches is the pane's instead and never reaches the text
/// view's own handling, while a drag of text is the text view's as ever.
extension ComposerField {
    override var readablePasteboardTypes: [NSPasteboard.PasteboardType] {
        super.readablePasteboardTypes + ChatPane.attachable
    }

    override func paste(_ sender: Any?) {
        if composer?.onPaste(pasteboard) != true { pasteAsPlainText(sender) }
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        let attached = composer?.onDrag(sender.draggingPasteboard) ?? []
        attaching = !attached.isEmpty
        return attaching ? attached : super.draggingEntered(sender)
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        attaching ? .copy : super.draggingUpdated(sender)
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        guard attaching else { return super.draggingExited(sender) }
        attaching = false
        _ = composer?.onDrag(nil)
    }

    override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        attaching || super.prepareForDragOperation(sender)
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        attaching ? composer?.onDropped(sender.draggingPasteboard) ?? false : super.performDragOperation(sender)
    }

    override func concludeDragOperation(_ sender: (any NSDraggingInfo)?) {
        guard attaching else { return super.concludeDragOperation(sender) }
        attaching = false
    }
}

/// The chips of what a chat's box holds to send, over its text: they wrap, and past their rows
/// they scroll.
@MainActor
final class AttachedChips: NSView {
    private(set) var chips: [(id: Int, view: FileChip)] = []
    private let scroll = NSScrollView()
    private let rows = FlippedView()
    private let look: Look
    var onRemove: @MainActor (Int) -> Void = { _ in }
    var onAgain: @MainActor (Int) -> Void = { _ in }

    init(look: Look) {
        self.look = look
        super.init(frame: .zero)
        scroll.documentView = rows
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.drawsBackground = false
        addSubview(scroll)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override var isFlipped: Bool {
        true
    }

    /// Shows `held`, each chip kept in place while its file is.
    func show(_ held: [ChatAttachments.Chip]) {
        let kept = Dictionary(uniqueKeysWithValues: chips.map { ($0.id, $0.view) })
        chips = held.map { chip in
            let content = FileChip.Content(chip)
            guard let view = kept[chip.id] else { return (chip.id, made(chip.id, content)) }
            view.show(content)
            return (chip.id, view)
        }
        for (id, view) in kept where !chips.contains(where: { $0.id == id }) {
            view.removeFromSuperview()
        }
        needsLayout = true
    }

    private func made(_ id: Int, _ content: FileChip.Content) -> FileChip {
        let chip = FileChip(content, look: look)
        chip.onRemove = { [weak self] in self?.onRemove(id) }
        chip.onAction = { [weak self] in self?.onAgain(id) }
        rows.addSubview(chip)
        return chip
    }

    /// Lays its chips out `width` wide: the height it takes, at most its rows', the rest scrolled to.
    func fit(_ width: Double) -> Double {
        let all = FileChip.flow(chips.map(\.view), width: width, rightToLeft: userInterfaceLayoutDirection == .rightToLeft)
        let most = Double(FileChipMeasure.rows) * (FileChipMeasure.height + FileChipMeasure.gap) - FileChipMeasure.gap
        rows.frame = NSRect(x: 0, y: 0, width: width, height: all)
        scroll.frame = NSRect(x: 0, y: 0, width: width, height: min(all, most))
        return min(all, most)
    }
}

extension FileChip.Content {
    /// A chip of the chat's box as it stands: its size once it landed, how far it is while it
    /// uploads, why it was refused, with Try Again where sending it again may land it.
    init(_ chip: ChatAttachments.Chip) {
        self.init(name: chip.name, removes: true, source: chip.source, folder: URL(filePath: chip.source, directoryHint: .checkFileSystem).hasDirectoryPath)
        switch chip.state {
        case let .uploading(fraction):
            detail = "\(Int((fraction * 100).rounded(.down)))%"
            progress = fraction
        case .landed:
            detail = OpenFile.amount(chip.size)
        case let .refused(words, again):
            detail = words
            wrong = true
            action = again ? ChatWords.tryAgain : nil
        }
    }

    /// A file a message carried, stored at `path` in its workspace: its name.
    init(carried path: String) {
        self.init(name: ChatWords.attached(path))
    }
}

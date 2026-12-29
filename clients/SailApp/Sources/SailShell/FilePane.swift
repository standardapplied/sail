import AppKit
import SailControls
import SailFiles
import SailLook
import SailTerminalWire

/// A workspace's file, open beside its terminals: typed in at once once whole (no mode), written
/// only by ⌘S, following the file while clean and never replacing typed text by itself (the spec
/// `sail-app-reads-a-file-and-opens-it-at-a-line-from-the-terminal`). Its title (``FileHeader``)
/// heads it in every state, read, text, Markdown, image or none: its name and Close, and the button
/// that brings forward what it covers while it covers; then the one line when the file changed or
/// went underneath; then the text, or the sentence saying why there is none. Escape or File ▸ Close
/// (⌘W) closes it wherever it holds the keys, and it holds them in every state: its text, its
/// image, its preview, or, with none of those, itself. A Markdown
/// file is read as a page (``MarkdownPreview``) or as its raw text, as the title's switch says: the
/// page shows the text as typed, saved or not, and leaves it as it was.
@MainActor
final class FilePane: NSView, NSTextViewDelegate, NSTextStorageDelegate {
    static let lineHeight = ButtonSize.small.height + Look.Space.xs
    /// Its title's row, the hairline under it included.
    static let headerHeight = ButtonSize.small.height + 2 * Look.Space.s

    /// Its model, read and acted on only here: outside the pane what it holds is asked by the
    /// accessors below, whether it is unsaved only through ``unsaved``, which decides an edit no
    /// delegate heard first.
    private var file: OpenFile
    /// The editor's find bar watched: put away (Esc in it, its Done), it gives the text the keys back (``findBarPutAway()``).
    private var findBarWatch: NSKeyValueObservation?
    let workspace: String
    var look: Look {
        didSet { if look != oldValue { paint() } }
    }

    /// Sends frames on the files connection.
    var send: @MainActor ([Frame]) -> Void = { _ in }
    /// The pane asks to close, the person having answered for its unsaved text.
    var onClose: @MainActor (_ replaced: Bool) -> Void = { _ in }
    /// Its text is unsaved, or clean again: the file's tree row carries the unsaved mark.
    var onUnsaved: @MainActor (Bool) -> Void = { _ in }
    /// The conflict sheet: the workspace's bytes it shows beside the pane's text, nil for a deleted
    /// file; `again` when Keep Mine met a file newer than the one the last sheet showed.
    var onCompare: @MainActor (_ theirs: OpenFile.Theirs?, _ again: Bool) -> Void = { _, _ in }
    /// Show Terminal, where the pane covers the terminals in a narrow tab, or Show Files, where it covers a thread's tree: what it
    /// covers comes forward.
    var onShowBehind: @MainActor () -> Void = {}
    /// Whether it covers what stands behind it (a tab too narrow for both, a thread's tree): the button that brings that forward is
    /// in its title.
    var covering = false {
        didSet { if covering != oldValue { header.covering = covering } }
    }

    /// The version the watch is to hold the file at moved.
    var onWatched: @MainActor (WatchedPath?) -> Void = { _ in }
    private var shownWatch: WatchedPath?

    let editor: PaneTextView
    var lineNumbers: LineNumbers {
        numbers
    }
    /// Whether the keys were last in its text or its image: so they stay counted while nothing in the
    /// window holds them, until a terminal or the tree takes them.
    private(set) var heldKeysLast = false
    /// The app's quiet overlay scroller over the text, whatever "Show scroll bars" says: a lane
    /// would stand as a second rule beside the files panel's separator.
    let scroll: QuietScrollView
    private let mono: LabelFont
    /// Its title, over all of it.
    let header: FileHeader
    /// The hairline under its title.
    private let headerRule = NSView()
    private let note = NSTextField(labelWithString: "")
    private let compare: SailButton
    private let discard: SailButton
    private let sentence = NSTextField(wrappingLabelWithString: "")
    private let copyPath: SailButton
    private let numbers: LineNumbers
    /// The file drawn, when it is an image: where the text would be.
    let image: ImageView
    /// A Markdown file's text read as a page, in its place while Preview is chosen.
    let preview: MarkdownPreview
    /// Preview or Raw, for a Markdown file: the switch in its title, set by the person's last choice.
    var mode = MarkdownMode.preview {
        didSet {
            guard mode != oldValue else { return }
            header.mode.chosen = mode
            show()
        }
    }

    /// The person chose Preview or Raw: their choice for the next Markdown file opened.
    var onMode: @MainActor (MarkdownMode) -> Void = { _ in }
    /// The edits of the view's text, counted, and the count the preview last read it at: a text it
    /// shows already is not read again.
    private var edits = 0
    private var previewed: Int?
    /// The quiet line over an image: its kind, pixels and bytes, or how far its read is.
    let facts = NSTextField(labelWithString: "")
    private var pixels: (width: Int, height: Int)?
    /// When an image's bytes began to arrive: its read is said in words only once it has taken
    /// ``Look/Timing/dropQuiet``, so one that is quick never flashes them.
    private var readingSince: Double?
    /// Skeleton lines in its text's place, while the file is read.
    private(set) var skeleton: FilesSkeleton?
    /// Lines of the text that a reload changed, barred until their time is up.
    private(set) var barred: (lines: IndexSet, until: Double)?
    private(set) var updatedAt: Double?
    /// When the workspace's bytes held for Compare were read: said on the sheet beside them.
    private(set) var theirsRead = Date()
    private var shownTheirs = ""
    /// What a save said (a refusal, not connected): kept until a save or a newer word on the file;
    /// `saveAgain` where ⌘S is what to do, named only while the keys are in the pane.
    private var said: (words: String, saveAgain: Bool)?
    /// What holds the window's keys, which decides whether the line names ⌘S.
    private lazy var keysWatch = HolderWatch { [weak self] in self?.sayNote() }
    /// The UTF-16 units the view took of the text the model gave it, the keys apart: what every
    /// write is checked against.
    private var taken = 0
    /// The slices made of the arriving text, those dealt to the view and those it took; and one to
    /// lose, as a broken slicing would: tests break the slicing so, to prove a view missing text is
    /// never typed in or saved.
    private var slicesMade = 0, slicesDealt = 0
    private(set) var slicesTaken = 0
    var losesSlice: Int?
    /// How many times the view's whole text was handed to a consumer (``wholeText``), which then
    /// walks all of it: what no key that changes the text's length does.
    private(set) var wholeTextReads = 0
    private var shownNote = OpenFile.Note.none
    private var applying = false
    var clock: @MainActor () -> Double = { CACurrentMediaTime() }

    /// `behind` is what the button of a covering pane says, bringing forward what it covers.
    init(path: FileName, entry: FileEntry, workspace: String, look: Look, mono: LabelFont, titles: TitleFont, behind: String = FileHeader.showTerminal) {
        file = OpenFile(path: path, entry: entry)
        self.workspace = workspace
        self.look = look
        self.mono = mono
        editor = PaneTextView(usingTextLayoutManager: true)
        header = FileHeader(look: look, behind: behind)
        compare = SailButton("Compare", kind: .quiet, size: .small, look: look, target: nil, action: nil)
        discard = SailButton("Discard mine", kind: .quiet, size: .small, look: look, target: nil, action: nil)
        copyPath = SailButton("Copy path", kind: .secondary, size: .small, look: look, target: nil, action: nil)
        scroll = QuietScrollView(look: look)
        numbers = LineNumbers(scrollView: scroll, orientation: .verticalRuler)
        image = ImageView(look: look)
        preview = MarkdownPreview(look: look, mono: mono, titles: titles)
        super.init(frame: .zero)
        build()
        paint()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override var isFlipped: Bool {
        true
    }

    /// Mirrored right to left, its title and line laid out again the way they now read.
    override var userInterfaceLayoutDirection: NSUserInterfaceLayoutDirection {
        didSet {
            guard userInterfaceLayoutDirection != oldValue else { return }
            header.userInterfaceLayoutDirection = userInterfaceLayoutDirection
            needsLayout = true
        }
    }

    private func build() {
        editor.userInterfaceLayoutDirection = .leftToRight
        findBarWatch = scroll.observe(\.isFindBarVisible, options: [.old, .new]) { [weak self] _, change in
            guard change.oldValue == true, change.newValue == false else { return }
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.findBarPutAway() } }
        }
        title()
        header.showBehind.target = self
        header.showBehind.action = #selector(showBehindPressed)
        header.close.target = self
        header.close.action = #selector(closePressed)
        header.mode.onChoose = { [weak self] mode in
            self?.mode = mode
            self?.onMode(mode)
        }
        compare.target = self
        compare.action = #selector(comparePressed)
        discard.target = self
        discard.action = #selector(discardPressed)
        copyPath.target = self
        copyPath.action = #selector(copyPathPressed)
        editor.isRichText = false
        editor.allowsUndo = true
        editor.isEditable = false
        editor.usesFindBar = true
        editor.isIncrementalSearchingEnabled = true
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.isAutomaticSpellingCorrectionEnabled = false
        editor.isContinuousSpellCheckingEnabled = false
        editor.smartInsertDeleteEnabled = false
        editor.font = mono.font(.code) as NSFont
        editor.textContainerInset = NSSize(width: Look.Space.xs, height: Look.Space.s)
        editor.isHorizontallyResizable = false
        editor.autoresizingMask = [.width]
        editor.delegate = self
        editor.textStorage?.delegate = self
        editor.onKeys = { [weak self] in self?.heldKeysLast = true }
        scroll.documentView = editor
        scroll.verticalRulerView = numbers
        scroll.hasVerticalRuler = true
        scroll.rulersVisible = true
        numbers.editor = editor
        facts.lineBreakMode = .byTruncatingTail
        image.onOutcome = { [weak self] in self?.imageEnded($0) }
        image.onZoom = { [weak self] in self?.show() }
        image.onKeys = { [weak self] in self?.heldKeysLast = true }
        preview.onKeys = { [weak self] in self?.heldKeysLast = true }
        editor.onEscape = { [weak self] in self?.closePressed() }
        headerRule.wantsLayer = true
        for view in [header, headerRule, note, compare, discard, facts, scroll, image, preview, sentence, copyPath] as [NSView] { addSubview(view) }
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        show()
    }

    /// The title as the file is named now: its folder quiet, its name.
    private func title() {
        let path = file.path.shown, cut = path.lastIndex(of: "/").map { path.index(after: $0) } ?? path.startIndex
        header.title(folder: String(path[..<cut]).replacingOccurrences(of: "/home/dev/workspace/", with: ""), file: file.name, path: path)
        setAccessibilityLabel(file.name)
    }

    /// The person moved or renamed the file in the app (M59): the pane follows it to `path`, its text
    /// kept, and reads it there by its own rule.
    func moved(to path: FileName) {
        act { $0.moved(to: path) }
        title()
    }

    // MARK: The connection

    /// Begins reading the file.
    func open() {
        act { $0.open() }
    }

    /// The one door every answer and action passes to the model by: an edit the text view told no
    /// delegate of (its own undo and redo) is decided first, so nothing reads "clean" before it.
    private func act(_ step: (inout OpenFile) -> OpenFile.Step) {
        settleEdits()
        apply(step(&file))
    }

    /// An edit no `textDidChange` reported, decided now.
    private func settleEdits() {
        if editedUnseen { decideEdit() }
    }

    /// The file it holds, as the tree names it.
    var path: FileName {
        file.path
    }

    var name: String {
        file.name
    }

    /// The workspace's bytes held for Compare, read while the text was unsaved and found different.
    var theirs: OpenFile.Theirs? {
        file.theirs
    }

    /// Whether its text is unsaved, any edit not yet decided decided first.
    var unsaved: Bool {
        settleEdits()
        return !file.clean
    }

    /// The frames this pane's requests are answered by, the watch's word on its file and its ticks:
    /// taken here, answering whether the frame was its own alone.
    func takes(_ frame: Frame) -> Bool {
        switch frame {
        case let .filesChanged(paths):
            if paths.contains(file.path) { act { $0.changed() } }
            return false
        case .filesTick:
            act { $0.tick() }
            return false
        case let .putAck(id, received) where id == upload?.id:
            send(upload?.acked(received) ?? [])
            return true
        default:
            guard let answer = Self.answer(frame), file.asked(answer.id) else { return false }
            if case let .written(id, _, _) = answer, id == upload?.id { upload = nil }
            if case let .conflict(id, _) = answer, id == upload?.id { upload = nil }
            if case let .refused(id, _, _) = answer, id == upload?.id { upload = nil }
            act { file in PanePhases.timed("model: an answer taken") { file.receive(answer) } }
            return true
        }
    }

    func admitted() {
        act { $0.admitted() }
    }

    /// Its edits forgotten (they are its own undo's, not the window's), so nothing typed in it can be undone, redone or named in
    /// Edit ▸ Undo once it is gone.
    func forgetUndo() {
        editor.undoManager?.removeAllActions()
    }

    /// Why its text cannot be saved now (signed out, its thread gone), said in its line and by the close question, which then
    /// offers Discard or Cancel; nil, it can be again.
    private(set) var unsaveable: String?

    func cannotSave(_ why: String?) {
        unsaveable = why
        said = why.map { ($0, false) }
        show()
    }

    /// The connection ended: the host lets go of an upload with it, and a close question's Save
    /// waiting on an answer is told it will not come.
    func disconnected() {
        settleEdits()
        file.disconnected()
        upload = nil
        abandonLeaving()
        show()
    }

    /// The watch's entry for the file, at the version the pane holds.
    var watched: WatchedPath? {
        file.version.isEmpty ? nil : WatchedPath(path: file.path, version: file.version)
    }

    /// The save on the wire, while its bytes are being sent.
    private var upload: FileUpload?

    /// What the model asks, as frames: a write becomes its upload's first frames; a save given up
    /// ends its upload on the wire.
    private func frames(_ asks: [OpenFile.Ask]) -> [Frame] {
        asks.flatMap { ask -> [Frame] in
            switch ask {
            case let .read(id, path, from): return [.filesRead(id: id, path: path, offset: from, length: OpenFile.limit + 1)]
            case let .cancel(id): return [.filesCancel(id: id)]
            case let .cancelSave(id):
                if upload?.id == id { upload = nil }
                return [.putCancel(id: id)]
            case let .write(id, path, base, seen, bytes):
                var upload = FileUpload(id: id, path: path, base: base, seen: seen, bytes: bytes)
                let first = upload.start()
                self.upload = upload
                return first
            }
        }
    }

    /// What a frame answers of the pane's requests, nil for a frame that answers none.
    static func answer(_ frame: Frame) -> OpenFile.Answer? {
        switch frame {
        case let .filesData(id, version, bytes, eof, whole, digest): .data(id: id, version: version, bytes: bytes, eof: eof, whole: whole, digest: digest)
        case let .filesRefused(id, kind, message): .refused(id: id, kind: kind, message: message)
        case let .filesWritten(id, digest, version): .written(id: id, digest: digest, version: version)
        case let .filesConflict(id, digest): .conflict(id: id, digest: digest)
        default: nil
        }
    }

    // MARK: What the person does

    /// The File menu's Download while the pane holds the keys: its file is brought to this Mac
    /// (for a workspace on this Mac, shown in Finder), as the tree's item does for its rows.
    var onDownload: @MainActor () -> Void = {}
    /// What that item is called for this pane's workspace.
    var downloadTitle = FilesPanel.download

    @objc func downloadFiles(_: Any?) {
        onDownload()
    }

    /// ⌘S: the checked save; not connected, it says so and writes nothing; under way, it is saved
    /// again once that one is answered.
    @objc func saveDocument(_: Any?) {
        guard let text = textToWrite() else { return }
        act { [taken] in $0.save(text, taken: taken) }
        if file.clean { finishLeaving() }
    }

    /// View > Show Preview or Show Raw, for a Markdown file: the other of the two, as the switch
    /// chooses it.
    @objc func toggleMarkdown(_: Any?) {
        guard previewable else { return }
        mode = mode == .preview ? .raw : .preview
        onMode(mode)
    }

    /// Whether the file is Markdown by its name (`.md`, `.markdown`, in any case): read as a page
    /// or as its text.
    var markdown: Bool {
        Self.markdown(file.name)
    }

    static func markdown(_ name: String) -> Bool {
        ["md", "markdown"].contains((name as NSString).pathExtension.lowercased())
    }

    /// Whether it offers Preview and Raw: a Markdown file that is text, not one shown as an image or
    /// a sentence in its place.
    var previewable: Bool {
        markdown && file.state == .text
    }

    /// Whether the preview stands in the text's place: Preview chosen where it is offered.
    private var previewing: Bool {
        previewable && mode == .preview
    }

    /// The view's whole text as one string, which a consumer then walks: the one way the pane reads
    /// all of it, counted (the preview copies its start alone). (Reading the view's string copies nothing; walking what it gives costs the length.)
    private var wholeText: String {
        wholeTextReads += 1
        return editor.string
    }

    /// The view's text to write, or nil with the reason said: half of a character (a lone surrogate,
    /// from a malformed paste) would be written as U+FFFD, other bytes than the person sees.
    private func textToWrite() -> String? {
        guard let held = editor.textStorage?.mutableString, let line = Self.loneSurrogateLine(held) else { return wholeText }
        said = ("Line \(line) holds half of a character, which can't be saved as text. Nothing was saved.", false)
        abandonLeaving()
        show()
        return nil
    }

    /// The 1-based line of the first UTF-16 surrogate in `text` without its other half, if any.
    static func loneSurrogateLine(_ text: NSString) -> Int? {
        let length = text.length, block = 65536
        var buffer = [unichar](repeating: 0, count: block), line = 1, at = 0, high = false
        while at < length {
            let count = min(block, length - at)
            text.getCharacters(&buffer, range: NSRange(location: at, length: count))
            for unit in buffer[..<count] {
                if high {
                    high = false
                    if (0xDC00 ... 0xDFFF).contains(unit) { continue }
                    return line
                }
                if (0xD800 ... 0xDBFF).contains(unit) {
                    high = true
                } else if (0xDC00 ... 0xDFFF).contains(unit) {
                    return line
                } else if unit == 10 {
                    line += 1
                }
            }
            at += count
        }
        return high ? line : nil
    }

    /// Closing: an unsaved pane asks Save, Discard, Cancel first.
    @objc func closePressed() {
        askToLeave(then: { [weak self] in self?.finishClosing() })
    }

    /// Before the pane's text is left (closed, another file opened into it, its tab closed, the app
    /// quit): an unsaved pane asks Save, Discard, Cancel, Save being the checked save. `leave` runs
    /// on Discard, or once the text is saved; `otherwise` on Cancel, and on a save that does not
    /// land (a conflict, a refusal, no connection, the connection lost), which cancels what was
    /// asked (M52). Text that cannot be saved now, as its holder says (`cannotSave`) or as it was
    /// told (``cannotSave(_:)``), asks Discard or Cancel, saying why.
    func askToLeave(cannotSave why: String? = nil, then leave: @escaping @MainActor () -> Void, otherwise: @escaping @MainActor () -> Void = {}) {
        guard unsaved, let window else { return leave() }
        let alert = NSAlert()
        if let unsaveable = why ?? unsaveable {
            alert.messageText = "Discard the changes to \(file.name)?"
            alert.informativeText = "They cannot be saved now. \(unsaveable)"
            alert.addButton(withTitle: "Discard")
            alert.addButton(withTitle: "Cancel")
            alert.buttons[0].keyEquivalent = ""
            return alert.beginSheetModal(for: window) { answer in
                MainActor.assumeIsolated { answer == .alertFirstButtonReturn ? leave() : otherwise() }
            }
        }
        alert.messageText = "Save the changes to \(file.name)?"
        alert.informativeText = "If you don't, what you typed is lost."
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Discard")
        alert.addButton(withTitle: "Cancel")
        alert.buttons[0].keyEquivalent = ""
        alert.beginSheetModal(for: window) { [weak self] answer in
            MainActor.assumeIsolated {
                guard let self else { return }
                switch answer {
                case .alertFirstButtonReturn:
                    self.leaving = (leave, otherwise)
                    self.saveDocument(nil)
                case .alertSecondButtonReturn: leave()
                default: otherwise()
                }
            }
        }
    }

    /// What waits on the save a close question began: left once it is saved, told otherwise if not.
    private var leaving: (leave: @MainActor () -> Void, otherwise: @MainActor () -> Void)?

    private func finishLeaving() {
        guard let leaving else { return }
        self.leaving = nil
        leaving.leave()
    }

    private func abandonLeaving() {
        guard let leaving else { return }
        self.leaving = nil
        leaving.otherwise()
    }

    /// The file closed on the workspace and the pane told gone: `replaced` when another file takes
    /// its place at once.
    func finishClosing(replaced: Bool = false) {
        forgetUndo()
        image.clear()
        send(frames(file.close().asks))
        onClose(replaced)
    }

    @objc private func showBehindPressed() {
        onShowBehind()
    }

    @objc private func comparePressed() {
        guard let theirs = file.theirs else { return }
        readTime(of: theirs)
        onCompare(theirs, false)
    }

    @objc func discardPressed() {
        act { $0.discardMine() }
    }

    /// Keep Theirs: the workspace's bytes the sheet showed.
    func keepTheirs(_ shown: OpenFile.Theirs) {
        act { $0.keepTheirs(shown) }
    }

    /// Keep Mine: the pane's text, against the version the sheet showed.
    func keepMine(against shown: OpenFile.Theirs) {
        guard let text = textToWrite() else { return }
        act { [taken] in $0.keepMine(text, taken: taken, shown: shown) }
    }

    func saveAnyway() {
        guard let text = textToWrite() else { return }
        act { [taken] in $0.saveAnyway(text, taken: taken) }
    }

    @objc private func copyPathPressed() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(file.path.shown, forType: .string)
    }

    /// The file's first read has settled: its text is whole in the view, or the pane says what it is instead (an image, why it is
    /// not shown).
    var settled: Bool {
        switch file.state {
        case .reading: false
        case .text: file.whole
        case .image, .notText, .tooLarge, .notAFile, .refused: true
        }
    }

    /// The file is text, which the person types in once it is whole.
    var holdsText: Bool {
        file.state == .text
    }

    /// The one line's words, nil while none shows.
    var noteWords: String? {
        note.isHidden ? nil : note.stringValue
    }

    /// The sentence in place of the text, nil while the text shows.
    var sentenceWords: String? {
        sentence.isHidden ? nil : sentence.stringValue
    }

    /// The line a ⌘-click went to, on its band; nil for none.
    var atLine: Int? {
        numbers.at
    }

    /// How many times ``caretLine`` walked the text, for the tests.
    private(set) var caretLinesCounted = 0

    /// The 1-based line the caret is on, counted by the text's own line ranges: walking a large
    /// file's characters through Swift took seconds.
    var caretLine: Int {
        caretLinesCounted += 1
        let text = editor.textStorage?.mutableString ?? NSMutableString(), at = min(editor.selectedRange().location, text.length)
        var line = 1, index = 0
        while index < text.length {
            let next = NSMaxRange(text.lineRange(for: NSRange(location: index, length: 0)))
            guard next <= at, next > index, next < text.length || at == text.length && next == at else { break }
            line += 1
            index = next
        }
        return line
    }

    /// The title's status words, empty while there are none.
    var statusWords: String {
        header.statusWords
    }

    /// A terminal or the tree took the keys: the file no longer counts as holding them.
    func keysTakenElsewhere() {
        heldKeysLast = false
    }

    /// Goes to `line` (1-based), as a ⌘-click on a terminal path asks: the caret at its start, in
    /// view, the line on its band; once the whole file is in, when it is not yet.
    func go(toLine line: Int) {
        guard file.whole else {
            pendingLine = line
            return
        }
        pendingLine = nil
        numbers.at = show(line: line)
    }

    /// The line a ⌘-click asked for, gone to once the whole file is in.
    private var pendingLine: Int?

    /// Opens at `line` (1-based), or the last line when the text has fewer: the caret at its start,
    /// the line scrolled into view; answers the line it reached.
    @discardableResult
    func show(line: Int) -> Int {
        let text = wholeText as NSString
        var location = 0, reached = 1
        for _ in 1 ..< max(line, 1) {
            let next = text.lineRange(for: NSRange(location: location, length: 0))
            guard NSMaxRange(next) < text.length else { break }
            location = NSMaxRange(next)
            reached += 1
        }
        editor.setSelectedRange(NSRange(location: location, length: 0))
        editor.scrollRangeToVisible(NSRange(location: location, length: 0))
        return reached
    }

    /// A key: decided at once.
    func textDidChange(_: Notification) {
        guard !applying else { return }
        decideEdit()
    }

    /// An edit of the text decided by its length, the text read only when its length is back to the
    /// base's.
    private func decideEdit() {
        editedUnseen = false
        numbers.at = nil
        let step = PanePhases.timed("model: a key decided") { file.edited(units: editor.textStorage?.length ?? 0) ?? file.edited(wholeText) }
        apply(step)
    }

    /// The find bar put away while the text is shown: the text takes the keys back, as a person finding in it goes back to it.
    /// AppKit leaves them on whatever comes next in the window's key loop otherwise (the preview hidden behind, or a SwiftUI view
    /// outside the pane on another Mac).
    private func findBarPutAway() {
        guard let window = editor.window, !editor.isHiddenOrHasHiddenAncestor, window.attachedSheet == nil else { return }
        window.makeFirstResponder(editor)
    }

    /// An edit of the text that no `textDidChange` follows, as the text view's own undo and redo:
    /// decided after the turn, so the unsaved mark and what a save writes follow it too.
    private var editedUnseen = false

    /// The ruler forgets its line count from the edited place on; an edit not the pane's own is
    /// decided, after the turn if no key's `textDidChange` decides it first.
    nonisolated func textStorage(_: NSTextStorage, didProcessEditing mask: NSTextStorageEditActions, range: NSRange, changeInLength _: Int) {
        guard mask.contains(.editedCharacters) else { return }
        let location = range.location
        MainActor.assumeIsolated {
            edits += 1
            numbers.forget(from: location)
            guard !applying, !editedUnseen else { return }
            editedUnseen = true
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.editedUnseen else { return }
                    self.decideEdit()
                }
            }
        }
    }

    // MARK: What it shows

    private func apply(_ step: OpenFile.Step) {
        send(frames(step.asks))
        for event in step.events {
            switch event {
            case let .arrived(piece): append(piece)
            case .allArrived:
                allArrived = true
                editableWhenIn()
            case .whole:
                editor.isEditable = true
                numbers.invalidate()
                if let line = pendingLine { go(toLine: line) }
            case let .replaced(text, units, chosen): replace(with: text, units: units, undoable: chosen)
            case .restarted: restart()
            case let .image(bytes, kind): image.show(Data(bytes), whole: { kind.holdsWhole(bytes) }, fits: ImageKind.fits)
            case .saved:
                said = nil
                if !file.clean { apply(file.edited(wholeText)) }
                finishLeaving()
            case let .conflict(theirs, again):
                abandonLeaving()
                readTime(of: theirs)
                onCompare(theirs, again)
            case .gone:
                abandonLeaving()
                onCompare(nil, false)
            case let .saveRefused(words):
                abandonLeaving()
                said = (words, false)
            case .notConnected:
                abandonLeaving()
                said = ("Not connected to \(workspace). Your changes are kept here.", false)
            case let .lostSave(applied):
                said = applied
                    ? ("Saved: your save reached \(workspace) before the connection dropped.", false)
                    : ("Not saved: the connection to \(workspace) dropped before your save reached it.", true)
            }
        }
        show()
    }

    /// What became of an image's bytes: drawn, its pixels are said; else the model says why not.
    private func imageEnded(_ outcome: ImageView.Outcome) {
        switch outcome {
        case let .drawn(width, height): pixels = (width, height)
        case .undecodable: file.undrawn(.undecodable)
        case let .tooManyPixels(width, height): file.undrawn(.tooManyPixels(width: width, height: height))
        }
        show()
    }

    /// The view the keys go to when the pane takes them: the image when one is drawn, the preview
    /// while it stands in the text's place, the text while it shows, else the pane itself (a
    /// sentence saying why there is no text: a PDF, a read that failed, a read under way).
    var keyView: NSView {
        !image.isHidden ? image : !preview.isHidden ? preview : !scroll.isHidden ? editor : self
    }

    /// It takes the keys itself only while it shows no text, image or preview to take them.
    override var acceptsFirstResponder: Bool {
        keyView === self
    }

    override func becomeFirstResponder() -> Bool {
        heldKeysLast = true
        return true
    }

    /// Escape, from its image, its preview or itself: it closes, an unsaved pane asking first.
    override func cancelOperation(_: Any?) {
        closePressed()
    }

    /// Escape reaching it (from itself, its image or its preview) closes it; every other key goes on up the chain.
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { return cancelOperation(nil) }
        super.keyDown(with: event)
    }

    /// The quiet line's words, nil while none shows.
    var factsWords: String? {
        facts.isHidden ? nil : facts.stringValue
    }

    /// The quiet line: a drawn image's kind, pixels and bytes, and its zoom while the person has
    /// zoomed; or how far an image's read is, once it has taken long enough to say.
    private func sayFacts() {
        if file.progress == nil { readingSince = nil } else if readingSince == nil { readingSince = clock() }
        var words = ""
        if case let .image(kind, bytes) = file.state, let pixels {
            words = kind.line(width: pixels.width, height: pixels.height, bytes: bytes) + (image.percent.map { " · \($0)%" } ?? "")
        }
        if let progress = file.progress, let readingSince, clock() - readingSince >= Look.Timing.dropQuiet {
            words = "Reading \(file.name) · \(OpenFile.amount(progress.read))" + (progress.of > progress.read ? " of \(OpenFile.amount(progress.of))" : "")
        }
        guard words != facts.stringValue || facts.isHidden != words.isEmpty else { return }
        facts.stringValue = words
        facts.isHidden = words.isEmpty
        needsLayout = true
    }

    /// Text arrived but not yet in the view, in slices: one slice a turn, so a 256 KiB chunk never
    /// holds the main thread for its whole append; the first goes in at once, for the first screen.
    private var slices: [String] = []
    private var allArrived = false
    private static let slice = 32 * 1024

    private func append(_ piece: String) {
        let text = piece as NSString
        var at = 0
        while at < text.length {
            let range = text.rangeOfComposedCharacterSequences(for: NSRange(location: at, length: min(Self.slice, text.length - at)))
            slices.append(text.substring(with: range))
            slicesMade += 1
            at = NSMaxRange(range)
        }
        if editor.textStorage?.length == 0 { appendSlice() }
        scheduleSlice()
    }

    private func scheduleSlice() {
        guard !slices.isEmpty else { return editableWhenIn() }
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                self?.appendSlice()
                self?.scheduleSlice()
            }
        }
    }

    private func appendSlice() {
        guard !slices.isEmpty else { return }
        applying = true
        defer { applying = false }
        let slice = slices.removeFirst()
        slicesDealt += 1
        guard slicesDealt != losesSlice else { return }
        PanePhases.timed("storage: a slice appended") { editor.textStorage?.append(NSAttributedString(string: slice, attributes: textAttributes)) }
        slicesTaken += 1
        taken += (slice as NSString).length
    }

    /// The view holds every slice: the model is told the units it took, and keys are taken once
    /// they are the whole file's (F15). Every slice made must have been taken, and the storage must
    /// hold exactly the units put in it, or the model is told of none, so a slice lost and another
    /// doubled cannot cancel out.
    private func editableWhenIn() {
        guard allArrived, slices.isEmpty, !file.whole else { return }
        let whole = slicesTaken == slicesMade && taken == editor.textStorage?.length ?? 0
        act { [taken] in $0.inView(whole ? taken : -1) }
    }

    /// The first read starts again: the view drops what it took of it.
    private func restart() {
        slices = []
        allArrived = false
        taken = 0
        (slicesMade, slicesDealt, slicesTaken) = (0, 0, 0)
        applying = true
        editor.textStorage?.setAttributedString(NSAttributedString())
        applying = false
        editor.isEditable = false
    }

    /// The workspace's text replaces the pane's, `units` UTF-16 units long: queued slices dropped,
    /// the first visible line and the selection kept where their lines survive, the lines that
    /// differ barred for ten seconds, "Updated just now" for three. One the person chose can be undone.
    private func replace(with text: String, units: Int, undoable: Bool) {
        slices = []
        numbers.at = nil
        (slicesMade, slicesDealt, slicesTaken) = (0, 0, 0)
        let old = wholeText, top = firstVisibleLine, selection = editor.selectedRange()
        let storage = editor.textStorage, all = NSRange(location: 0, length: storage?.length ?? 0), new = NSAttributedString(string: text, attributes: textAttributes)
        applying = true
        if undoable, editor.isEditable, editor.shouldChangeText(in: all, replacementString: text) {
            storage?.replaceCharacters(in: all, with: new)
            editor.didChangeText()
        } else {
            storage?.setAttributedString(new)
            editor.undoManager?.removeAllActions()
        }
        applying = false
        taken = storage?.length == units ? units : -1
        let length = (text as NSString).length
        editor.setSelectedRange(NSRange(location: min(selection.location, length), length: min(selection.length, max(length - selection.location, 0))))
        show(line: top)
        if !old.isEmpty {
            barred = (Self.differing(old, text).other, clock() + Look.Timing.changed)
            updatedAt = clock()
            for after in [Look.Timing.updated, Look.Timing.changed] {
                DispatchQueue.main.asyncAfter(deadline: .now() + after) { [weak self] in
                    MainActor.assumeIsolated { self?.show() }
                }
            }
        }
        numbers.invalidate()
    }

    /// The lines that differ on each side, by what the two share at their start and end: the bars
    /// of a reload in the pane and of both sides of the sheet.
    static func differing(_ one: String, _ other: String) -> (one: IndexSet, other: IndexSet) {
        let was = one.components(separatedBy: "\n"), now = other.components(separatedBy: "\n")
        var head = 0
        while head < min(was.count, now.count), was[head] == now[head] {
            head += 1
        }
        var tail = 0
        while tail < min(was.count, now.count) - head, was[was.count - 1 - tail] == now[now.count - 1 - tail] {
            tail += 1
        }
        func lines(_ count: Int) -> IndexSet {
            head < count - tail ? IndexSet(integersIn: (head + 1) ... (count - tail)) : IndexSet()
        }
        return (lines(was.count), lines(now.count))
    }

    /// When the workspace's bytes now held for Compare were read: said on the sheet beside them.
    private func readTime(of theirs: OpenFile.Theirs) {
        guard theirs.digest != shownTheirs else { return }
        shownTheirs = theirs.digest
        theirsRead = Date()
    }

    private var firstVisibleLine: Int {
        let text = wholeText as NSString
        guard let manager = editor.textLayoutManager, let fragment = manager.textLayoutFragment(for: CGPoint(x: 0, y: scroll.contentView.bounds.minY)),
              let content = manager.textContentManager else { return 1 }
        let offset = content.offset(from: content.documentRange.location, to: fragment.rangeInElement.location)
        return text.substring(to: min(offset, text.length)).reduce(1) { $1 == "\n" ? $0 + 1 : $0 }
    }

    private var textAttributes: [NSAttributedString.Key: Any] {
        [.font: mono.font(.code) as NSFont, .foregroundColor: NSColor(look.text)]
    }

    /// The one line: what a save said, ⌘S named in it only while the keys are in the pane
    /// (``KeyHolder``), the one place its Save reaches; else the file's note.
    private func sayNote() {
        let words: String? = said.map { $0.saveAgain && KeyHolder.isIn(self) ? "\($0.words) \(Keys.chord(.save).said) to save again." : $0.words } ?? {
            switch file.note {
            case .none: nil
            case .changed: "Changed on the workspace while you typed."
            case .deleted: "\(file.name) was deleted on the workspace."
            case .deletedWhileTyped: "\(file.name) was deleted on the workspace while you typed."
            case .tooLarge: OpenFile.tooLargeNow(file.name)
            case .notShownWhole: OpenFile.notShownWhole(file.name)
            }
        }()
        guard words != noteWords else { return }
        note.stringValue = words ?? ""
        note.isHidden = words == nil
        needsLayout = true
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        keysWatch.watch(newWindow)
    }

    /// The title's unsaved mark, status and switch, the one line, and the text, its preview or the
    /// sentence, as the file says now; the keys, where they were in what it hides, to what it shows.
    private func show() {
        if file.note != shownNote {
            shownNote = file.note
            if file.note != .none { said = nil }
        }
        let unsaved = !file.clean
        if header.unsaved != unsaved {
            header.unsaved = unsaved
            onUnsaved(unsaved)
        }
        header.statusWords = file.clean && updatedAt.map { clock() - $0 < Look.Timing.updated } == true ? "Updated just now" : ""
        sayNote()
        compare.isHidden = file.note != .changed || said != nil
        discard.isHidden = !(file.note == .changed || file.note == .deletedWhileTyped) || said != nil
        header.markdown = previewable
        let drawn = if case .image = file.state { true } else { false }
        let previewing = self.previewing, holder = window?.firstResponder, keys = keyView
        let heldTheKeys = (holder as? NSView).map { $0 === keys || $0.isDescendant(of: preview) } ?? heldKeysLast
        if drawn == image.isHidden {
            if !drawn {
                image.clear()
                pixels = nil
            }
            image.isHidden = !drawn
        }
        image.alphaValue = file.note == .deleted ? Look.dim : 1
        sayFacts()
        let sentenceWords: String? = switch file.state {
        case .reading, .text, .image: nil
        case let .notText(words), let .tooLarge(words), let .notAFile(words), let .refused(words): words
        }
        sentence.stringValue = sentenceWords ?? ""
        sentence.isHidden = sentenceWords == nil
        copyPath.isHidden = sentenceWords == nil
        scroll.isHidden = sentenceWords != nil || drawn || previewing
        scroll.alphaValue = file.note == .deleted ? Look.dim : 1
        preview.isHidden = !previewing
        preview.alphaValue = scroll.alphaValue
        if keyView !== keys, heldTheKeys { window?.makeFirstResponder(keyView) }
        if previewing { showPreview() }
        numbers.barred = barred.flatMap { clock() < $0.until ? $0.lines : nil } ?? IndexSet()
        awaitText(taking: drawn ? image : sentenceWords != nil ? sentence : previewing ? preview : scroll)
        if let theirs = file.theirs { readTime(of: theirs) }
        if watched != shownWatch {
            shownWatch = watched
            onWatched(watched)
        }
        needsLayout = true
    }

    /// Skeleton lines where its text will stand, while the file is read (DESIGN-SYSTEM.md section 3.6, "Every wait": a file being
    /// read): nothing for ``Look/Timing/skeletonDelay``, so a file read at once flashes none; how far the read is stays its
    /// quiet line's to say. What it reads to, `content`, takes their place the moment it comes, fading in where they showed.
    private func awaitText(taking content: NSView) {
        let reading = file.state == .reading
        if reading, skeleton == nil {
            let start = Double(numbers.ruleThickness) + Double(editor.textContainerInset.width) + Double(editor.textContainer?.lineFragmentPadding ?? 0)
            let made = FilesSkeleton(.text(start: start, top: Double(editor.textContainerInset.height)), said: "Reading \(file.name)", waitsOn: nil, look: look)
            made.userInterfaceLayoutDirection = userInterfaceLayoutDirection
            addSubview(made, positioned: .above, relativeTo: scroll)
            skeleton = made
        } else if !reading, let skeleton {
            Motion.arrive(content, after: skeleton, shown: skeleton.shown)
            self.skeleton = nil
        }
    }

    /// The preview in the look now, showing the text as it is now, whole in the view: given the
    /// view's own storage, of which it copies the start, and again only once the text changed.
    private func showPreview() {
        preview.look = look
        guard previewed != edits, slices.isEmpty else { return }
        previewed = edits
        preview.show(editor.textStorage?.mutableString ?? "")
    }

    private func paint() {
        layer?.backgroundColor = NSColor(Tint(look.surface)).cgColor
        if !preview.isHidden { preview.look = look }
        header.look = look
        headerRule.layer?.backgroundColor = NSColor(look.separator).cgColor
        note.textColor = NSColor(look.text)
        sentence.textColor = NSColor(look.text)
        for button in [compare, discard, copyPath] { button.look = look }
        image.look = look
        facts.textColor = NSColor(look.textSecondary)
        facts.font = .interface(.small)
        editor.textColor = NSColor(look.text)
        editor.insertionPointColor = NSColor(look.text)
        editor.paintSelection(look)
        editor.backgroundColor = NSColor(Tint(look.surface))
        scroll.look = look
        numbers.look = look
        skeleton?.look = look
        note.font = .interface(.label)
    }

    /// A label's words as drawn, measured from them: its intrinsic size lags a change of font.
    static func measured(_ label: NSTextField) -> NSSize {
        let size = label.attributedStringValue.size()
        return NSSize(width: label.stringValue.isEmpty ? 0 : (Double(size.width) + 2 * NSTextField.labelPadding).rounded(.up), height: (Double(size.height)).rounded(.up))
    }

    override func layout() {
        super.layout()
        LayoutPasses.ran(in: self)
        let width = Double(bounds.width), height = Double(bounds.height), pad = Look.Space.m
        header.frame = NSRect(x: pad, y: 0, width: max(width - 2 * pad, 0), height: Self.headerHeight - Look.hairline)
        headerRule.frame = NSRect(x: 0, y: Self.headerHeight - Look.hairline, width: width, height: Look.hairline)
        var top = Self.headerHeight
        if !note.isHidden {
            let buttons = [discard, compare].filter { !$0.isHidden }
            let buttonsWidth = buttons.reduce(0.0) { $0 + Double($1.intrinsicContentSize.width) + Look.Space.s }
            let size = Self.measured(note)
            let split = OneLine.actionsUnder(words: Double(size.width), actions: buttonsWidth, room: width - 2 * pad)
            note.frame = NSRect(x: pad, y: top + (Self.lineHeight - Double(size.height)) / 2, width: split ? width - 2 * pad : max(width - pad - buttonsWidth - pad, 0), height: Double(size.height))
            if split { top += Self.lineHeight }
            var end = width - pad
            for button in buttons {
                let size = button.intrinsicContentSize
                button.frame = NSRect(x: end - Double(size.width), y: top + (Self.lineHeight - Double(size.height)) / 2, width: Double(size.width), height: Double(size.height))
                end = Double(button.frame.minX) - Look.Space.s
            }
            top += Self.lineHeight
        }
        let rightToLeft = userInterfaceLayoutDirection == .rightToLeft
        if !facts.isHidden {
            let size = Self.measured(facts)
            facts.frame = NSRect(x: pad, y: top + (Self.lineHeight - Double(size.height)) / 2, width: max(width - 2 * pad, 0), height: Double(size.height))
            top += Self.lineHeight
        }
        note.alignment = rightToLeft ? .right : .left
        facts.alignment = note.alignment
        if rightToLeft {
            for view in [note, compare, discard] as [NSView] { view.frame.origin.x = width - view.frame.maxX }
        }
        scroll.frame = NSRect(x: 0, y: top, width: width, height: max(height - top, 0))
        skeleton?.frame = scroll.frame
        image.frame = scroll.frame
        preview.frame = scroll.frame
        let sentenceSize = sentence.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: max(width - 2 * pad, 0), height: .greatestFiniteMagnitude)) ?? .zero
        sentence.frame = NSRect(x: pad, y: top + pad, width: max(width - 2 * pad, 0), height: Double(sentenceSize.height))
        let copySize = copyPath.intrinsicContentSize
        copyPath.frame = NSRect(x: pad, y: Double(sentence.frame.maxY) + Look.Space.s, width: Double(copySize.width), height: Double(copySize.height))
    }
}

/// How a Markdown file is read in its pane: as a page, or as the text it is; the person's last
/// choice kept on this Mac, for the next file.
package enum MarkdownMode: String, CaseIterable, Sendable {
    case preview, raw

    static let key = "files.markdownMode"

    /// The choice kept in `defaults`; Preview until one is made, or for a value it does not know.
    static func stored(in defaults: UserDefaults) -> Self {
        defaults.string(forKey: key).flatMap(Self.init(rawValue:)) ?? .preview
    }

    func store(in defaults: UserDefaults) {
        defaults.set(rawValue, forKey: Self.key)
    }

    var said: String {
        switch self {
        case .preview: "Preview"
        case .raw: "Raw"
        }
    }
}

/// An open file's title, over its pane in every state: the file's folder quiet and its name in full ink, the state mark in
/// ink while it is unsaved (`StateMark`), a word of its state, for a Markdown file the switch
/// between Preview and Raw (``Segments``, the pane's), Show Terminal while the pane covers the
/// terminals, and Close at its trailing end. Narrow, the folder is cut at its head first, the name
/// in its middle last; Close never leaves. Either part cut says the whole path on hover.
@MainActor
package final class FileHeader: NSView {
    let folder = NSTextField(labelWithString: "")
    let name = NSTextField(labelWithString: "")
    let unsavedMark = StateMark()
    let status = NSTextField(labelWithString: "")
    let close: SailButton
    let showBehind: SailButton
    package let mode: Segments<MarkdownMode>

    package var look: Look {
        didSet { if look != oldValue { paint() } }
    }

    package var unsaved: Bool {
        get { !unsavedMark.isHidden }
        set {
            unsavedMark.isHidden = !newValue
            needsLayout = true
        }
    }

    /// The file is Markdown: the switch between Preview and Raw shows.
    package var markdown: Bool {
        get { !mode.isHidden }
        set {
            guard newValue == mode.isHidden else { return }
            mode.isHidden = !newValue
            needsLayout = true
        }
    }

    var statusWords: String {
        get { status.stringValue }
        set { if status.stringValue != newValue { status.stringValue = newValue } }
    }

    package var covering = false {
        didSet {
            showBehind.isHidden = !covering
            needsLayout = true
        }
    }

    override package var userInterfaceLayoutDirection: NSUserInterfaceLayoutDirection {
        didSet {
            for view in subviews {
                view.userInterfaceLayoutDirection = userInterfaceLayoutDirection
            }
            needsLayout = true
        }
    }

    /// What the button of a covering pane says in a workspace's tab, bringing its terminals forward.
    package static let showTerminal = "Show terminal"

    package init(look: Look, behind: String = FileHeader.showTerminal) {
        self.look = look
        close = SailButton(icon: .close, label: ThreadWords.close, size: .small, look: look, target: nil, action: nil)
        showBehind = SailButton(behind, kind: .quiet, size: .small, look: look, target: nil, action: nil)
        mode = Segments(MarkdownMode.allCases, chosen: .preview, height: ButtonSize.small.height, voice: "View", look: look, said: \.said)
        super.init(frame: .zero)
        wantsLayer = true
        folder.lineBreakMode = .byTruncatingHead
        name.lineBreakMode = .byTruncatingMiddle
        unsavedMark.isHidden = true
        unsavedMark.setAccessibilityElement(true)
        unsavedMark.setAccessibilityLabel("Unsaved")
        showBehind.isHidden = true
        mode.isHidden = true
        for view in [folder, name, unsavedMark, status, mode, showBehind, close] as [NSView] { addSubview(view) }
        paint()
    }

    @available(*, unavailable)
    package required init?(coder _: NSCoder) {
        nil
    }

    override package var isFlipped: Bool {
        true
    }

    /// The file as named now: `folder` quiet before its name `file`, `path` whole on hover.
    package func title(folder words: String, file: String, path: String) {
        folder.stringValue = words
        name.stringValue = file
        folder.tipWhenCut(path)
        name.tipWhenCut(path)
        needsLayout = true
    }

    private func paint() {
        folder.textColor = NSColor(look.textTertiary)
        name.textColor = NSColor(look.text)
        status.textColor = NSColor(look.textTertiary)
        unsavedMark.paint = .unsaved(look)
        for button in [close, showBehind] { button.look = look }
        mode.look = look
        for label in [folder, name, status] { label.font = .interface(.label) }
    }

    /// Close's box at the trailing edge, Show Terminal 8 pt before it and the switch 8 pt before
    /// that; the folder and the name from the leading edge, the folder given what the name leaves,
    /// the unsaved mark 6 pt after the name and the status 8 pt after the mark. Right to left,
    /// mirrored.
    override package func layout() {
        super.layout()
        LayoutPasses.ran(in: self)
        let width = Double(bounds.width), middle = Double(bounds.height) / 2
        func centred(_ size: NSSize, at x: Double, width: Double? = nil) -> NSRect {
            NSRect(x: x, y: middle - Double(size.height) / 2, width: width ?? Double(size.width), height: Double(size.height))
        }
        close.frame = close.frame(forAlignmentRect: centred(close.intrinsicContentSize, at: width - Double(close.intrinsicContentSize.width)))
        var end = Double(close.alignmentRect(forFrame: close.frame).minX)
        if !showBehind.isHidden {
            let size = showBehind.intrinsicContentSize
            showBehind.frame = showBehind.frame(forAlignmentRect: centred(size, at: end - Look.Space.s - Double(size.width)))
            end = Double(showBehind.alignmentRect(forFrame: showBehind.frame).minX)
        }
        if !mode.isHidden {
            let size = mode.fittingSize
            mode.frame = centred(size, at: end - Look.Space.s - Double(size.width))
            end = Double(mode.frame.minX)
        }
        let folderSize = FilePane.measured(folder), nameSize = FilePane.measured(name), room = end - Look.Space.s
        let folderWidth = min(Double(folderSize.width), max(room - Double(nameSize.width) - RowStyle.fileName.clear, 0))
        folder.frame = centred(folderSize, at: 0, width: folderWidth)
        name.frame = centred(nameSize, at: folderWidth, width: max(min(Double(nameSize.width), room - folderWidth - RowStyle.fileName.clear), 0))
        unsavedMark.frame = NSRect(x: (Double(name.frame.maxX) + RowStyle.fileName.markGap).rounded(), y: (middle - StateMarkPaint.side / 2).rounded(), width: StateMarkPaint.side, height: StateMarkPaint.side)
        status.frame = centred(status.intrinsicContentSize, at: Double(unsavedMark.frame.maxX) + Look.Space.s, width: max(end - Double(unsavedMark.frame.maxX) - 2 * Look.Space.s, 0))
        let rightToLeft = userInterfaceLayoutDirection == .rightToLeft
        for label in [folder, name, status] { label.alignment = rightToLeft ? .right : .left }
        if rightToLeft {
            for view in subviews { view.frame.origin.x = width - view.frame.maxX }
        }
    }
}

/// The text's line numbers, in the ruler beside it, and a 2 pt bar beside each line a reload
/// changed: numbered by the paragraphs the layout shows, counted once from the text's start up to
/// the first shown and cached until the text changes.
@MainActor
final class LineNumbers: NSRulerView {
    weak var editor: NSTextView?
    let font = NSFont.digits(.micro)
    var look = Look.light {
        didSet { needsDisplay = true }
    }

    var barred = IndexSet() {
        didSet { if barred != oldValue { needsDisplay = true } }
    }

    /// The line a ⌘-click went to, until the text changes: on a band of the chosen tile across the
    /// gutter and the text, as it says where you are, not where input goes.
    var at: Int? {
        didSet {
            guard at != oldValue else { return }
            needsDisplay = true
            editor?.needsDisplay = true
        }
    }

    /// The band under the line a ⌘-click went to, in the editor's coordinates and as wide as it;
    /// nil while that line is not shown. With no such line it walks nothing, as the editor asks on
    /// every draw, each key typed in a large file among them.
    var band: NSRect? {
        guard at != nil, let editor, let scroll = scrollView, let row = rows.first(where: \.at) else { return nil }
        return NSRect(x: 0, y: row.y + Double(scroll.contentView.bounds.minY), width: Double(editor.bounds.width), height: row.height)
    }

    private var starts: [Int] = [0]
    private var counted = 0

    override init(scrollView: NSScrollView?, orientation: NSRulerView.Orientation) {
        super.init(scrollView: scrollView, orientation: orientation)
        ruleThickness = 44
        clipsToBounds = true
    }

    @available(*, unavailable)
    required init(coder _: NSCoder) {
        fatalError("not made from a coder")
    }

    /// The text changed: the line count starts again.
    func invalidate() {
        starts = [0]
        counted = 0
        needsDisplay = true
    }

    /// The text changed at `location`: the lines counted before it stand, the rest are counted again.
    func forget(from location: Int) {
        while starts.count > 1, let last = starts.last, last > location {
            starts.removeLast()
        }
        counted = min(counted, starts.last ?? 0)
        needsDisplay = true
    }

    /// The 1-based line holding character `offset`, counting only as far as it.
    private func line(of offset: Int, in text: NSString) -> Int {
        while counted < offset, counted < text.length {
            let range = text.lineRange(for: NSRange(location: counted, length: 0))
            counted = NSMaxRange(range)
            if counted < text.length || text.length > 0 && text.character(at: text.length - 1) == 10 { starts.append(counted) }
        }
        var low = 0, high = starts.count - 1
        while low < high {
            let middle = (low + high + 1) / 2
            if starts[middle] <= offset { low = middle } else { high = middle - 1 }
        }
        return low + 1
    }

    /// One shown line of the text: its number, where its rows start in the ruler and how tall
    /// they are together (a wrapped line's every row), and whether it is barred.
    struct Row: Equatable {
        let number: Int
        let y: Double
        let height: Double
        let barred: Bool
        /// The line a ⌘-click went to.
        var at = false
    }

    /// The lines shown now, each with its rows' extent: what the ruler draws.
    var rows: [Row] {
        guard let editor, let manager = editor.textLayoutManager, let content = manager.textContentManager, let scroll = scrollView else { return [] }
        let text: NSString = editor.textStorage?.mutableString ?? "", visible = scroll.contentView.bounds, inset = Double(editor.textContainerInset.height)
        guard let first = manager.textLayoutFragment(for: CGPoint(x: 0, y: Double(visible.minY) - inset)) else { return [] }
        var rows: [Row] = []
        manager.enumerateTextLayoutFragments(from: first.rangeInElement.location, options: [.ensuresLayout]) { fragment in
            let frame = fragment.layoutFragmentFrame
            guard Double(frame.minY) + inset <= Double(visible.maxY) else { return false }
            let offset = content.offset(from: content.documentRange.location, to: fragment.rangeInElement.location)
            let number = line(of: offset, in: text)
            rows.append(Row(number: number, y: Double(frame.minY) + inset - Double(visible.minY), height: Double(frame.height), barred: barred.contains(number), at: number == at))
            return true
        }
        return rows
    }

    override func drawHashMarksAndLabels(in rect: NSRect) {
        PanePhases.timed("ruler: drawn") { drawRows(in: rect) }
    }

    private func drawRows(in _: NSRect) {
        NSColor(Tint(look.surface)).setFill()
        bounds.fill()
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor(look.textTertiary)]
        for row in rows {
            if row.at {
                NSColor(look.fillChosen).setFill()
                NSRect(x: 0, y: row.y, width: Double(ruleThickness), height: row.height).fill(using: .sourceOver)
            }
            if row.barred {
                NSColor(look.textSecondary).setFill()
                NSRect(x: Double(ruleThickness) - RowStyle.gutter.bar, y: row.y, width: RowStyle.gutter.bar, height: row.height).fill()
            }
            let label = "\(row.number)" as NSString, size = label.size(withAttributes: attributes)
            label.draw(at: NSPoint(x: Double(ruleThickness) - RowStyle.gutter.numberEnd - Double(size.width), y: row.y + 1), withAttributes: attributes)
        }
    }
}

/// The pane's text view, telling the pane when it takes the keys.
@MainActor
final class PaneTextView: NSTextView {
    var onKeys: @MainActor () -> Void = {}
    /// Escape: the pane closes, in place of the text view's completion list.
    var onEscape: @MainActor () -> Void = {}
    /// What takes files of this Mac and the tree's rows dragged over the text: the Files' column, which lands them in the folder
    /// it shows (``FilesBeside``); a drag of text stays the text's own.
    weak var dropTaker: NSView?

    override func cancelOperation(_: Any?) {
        onEscape()
    }

    /// The column, where the drag holds files or rows: nil for one of text.
    private func passes(_ info: (any NSDraggingInfo)?) -> NSView? {
        guard let info, let dropTaker else { return nil }
        let board = info.draggingPasteboard
        return !board.filePaths.isEmpty || board.types?.contains(SailList.rowType) == true ? dropTaker : nil
    }

    override func draggingEntered(_ info: any NSDraggingInfo) -> NSDragOperation {
        passes(info)?.draggingEntered(info) ?? super.draggingEntered(info)
    }

    override func draggingUpdated(_ info: any NSDraggingInfo) -> NSDragOperation {
        passes(info)?.draggingUpdated(info) ?? super.draggingUpdated(info)
    }

    override func draggingExited(_ info: (any NSDraggingInfo)?) {
        if let taker = passes(info) { taker.draggingExited(info) } else { super.draggingExited(info) }
    }

    override func prepareForDragOperation(_ info: any NSDraggingInfo) -> Bool {
        passes(info)?.prepareForDragOperation(info) ?? super.prepareForDragOperation(info)
    }

    override func performDragOperation(_ info: any NSDraggingInfo) -> Bool {
        passes(info)?.performDragOperation(info) ?? super.performDragOperation(info)
    }

    /// Its own undo, not the window's: a file's edits are undone only in its pane, and go with it.
    private let ownUndo = UndoManager()

    override var undoManager: UndoManager? {
        ownUndo
    }

    /// Edit ▸ Undo (⌘Z) undoes the file's own last edit: the menu's action stops here, so it never reaches the window's undo,
    /// which holds other text's edits.
    @objc func undo(_: Any?) {
        breakUndoCoalescing()
        ownUndo.undo()
    }

    /// Edit ▸ Redo (⇧⌘Z) redoes the file's own last undone edit.
    @objc func redo(_: Any?) {
        ownUndo.redo()
    }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        switch item.action {
        case #selector(undo(_:)): ownUndo.canUndo
        case #selector(redo(_:)): ownUndo.canRedo
        default: super.validateUserInterfaceItem(item)
        }
    }

    /// Its ground, and over it the band of the line a ⌘-click went to.
    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        guard let numbers = enclosingScrollView?.verticalRulerView as? LineNumbers, let band = numbers.band else { return }
        NSColor(numbers.look.fillChosen).setFill()
        band.fill(using: .sourceOver)
    }

    override func becomeFirstResponder() -> Bool {
        let taken = super.becomeFirstResponder()
        if taken { onKeys() }
        return taken
    }

    /// Hidden, with the preview in its place or the pane behind the terminals, it gives up the
    /// keys: no one sees what is typed in it.
    override func viewDidHide() {
        super.viewDidHide()
        if window?.firstResponder === self { window?.makeFirstResponder(nil) }
    }
}

/// Where the main thread's time goes in a file pane, by phase, while the drive measures: each
/// phase's total and its longest single span, in seconds.
@MainActor
package enum PanePhases {
    package static var measuring = false
    package private(set) static var phases: [String: (total: Double, longest: Double)] = [:]

    package static func resetPhases() {
        phases = [:]
    }

    /// Runs `work` as phase `name`, timed only while the drive measures.
    package static func timed<Result>(_ name: String, _ work: () -> Result) -> Result {
        guard measuring else { return work() }
        let began = CACurrentMediaTime()
        defer {
            let spent = CACurrentMediaTime() - began, held = phases[name] ?? (0, 0)
            phases[name] = (held.total + spent, max(held.longest, spent))
        }
        return work()
    }
}

extension FilePane: NSMenuItemValidation {
    /// Every item that reaches the pane can be done, Show Preview or Show Raw where it offers them
    /// alone, named for the other mode; Download is named for the pane's workspace.
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(downloadFiles(_:)) { item.title = downloadTitle }
        guard item.action == #selector(toggleMarkdown(_:)) else { return true }
        item.title = mode == .preview ? "Show Raw" : "Show Preview"
        return previewable
    }
}

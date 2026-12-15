import AppKit
import SailAPI
import SailControls
import SailLook
import SailSession
import SailShell
import SailTerminal
import SailTerminalWire

/// A thread's Files in their drawer beside its conversation, to its owner: connecting as their first ticket is asked, refused with Try
/// Again, Sail not connected, the computer none, starting, stopped and failed, each offering what Files offer (Start computer, Try
/// Again); the tree; a file over the tree with Preview | Raw, Show Files and its close; and the thread with its conversation and a
/// file open beside it, as the approved sheet draws it, and right to left.
@MainActor
extension GalleryEntry {
    static let threadFiles = GalleryEntry(name: "thread-files", title: "Thread files", columns: 2, specimens: threadFilesShown)

    /// The drawer's width and height, and the whole thread's width.
    static let filesSide = 480.0, filesTall = 560.0, filesThread = 1120.0

    static func threadFilesShown(look: Look, mono: LabelFont) -> [Specimen] {
        guard let titleFont = try? TitleFont(directory: Gallery.fonts) else { return [] }
        func standing(_ label: String, _ view: NSView, width: Double = filesSide, height: Double = filesTall, rightToLeft: Bool = false) -> Specimen {
            let size = NSSize(width: width, height: height)
            view.frame = NSRect(origin: .zero, size: size)
            return Specimen(label: label, view: view, size: size, rightToLeft: rightToLeft) { _ in view.layoutSubtreeIfNeeded() }
        }
        func said(_ label: String, title: String, body: String = "", again: Bool = false) -> Specimen {
            let actions = again ? [SailButton(Said.tryAgain, kind: .secondary, look: look, target: nil, action: nil)] : []
            return standing(label, Column(side(.files), place: EmptyState(icon: .folder, title: title, body: body, actions: actions, look: look, titleFont: titleFont), look: look))
        }
        func computer(_ label: String, _ said: ComputerSaid) -> Specimen {
            standing(label, Column(side(.files), place: said.state(in: .files, look: look, titleFont: titleFont, target: nil, action: nil), look: look))
        }
        func side(_ part: ThreadPart, inPlace: Bool = false) -> NSView {
            DrawerHeader(part, inPlace: inPlace, look: look)
        }
        func tree() -> NSView {
            let names: [(String, Bool)] = [("Sources", true), ("Tests", true), ("docs", true), ("Package.swift", false), ("README.md", false), ("CHANGELOG.md", false)]
            return ListedFiles.panel(names.map { name, folder in
                FileEntry(name: FileName(name), kind: .known(folder ? .folder : .file), target: .known(.none), size: folder ? 0 : 2048, mtimeNanos: 0, mode: folder ? 0o755 : 0o644)
            }, workspace: "t-1f2e3d4c", look: look, mono: mono, titleFont: titleFont)
        }
        func file() -> NSView {
            let header = FileHeader(look: look, behind: ThreadWords.showFiles)
            header.title(folder: "tide/docs/", file: "README.md", path: "/home/dev/workspace/tide/docs/README.md")
            header.markdown = true
            header.mode.chosen = .preview
            header.covering = true
            let preview = MarkdownPreview(look: look, mono: mono, titles: titleFont)
            let (start, whole) = MarkdownPreview.start(of: readme as NSString), read = MarkdownPreview.read(start, whole: whole)
            preview.show(read.blocks, whole: read.whole)
            return Column(header, place: preview, look: look, headed: Look.Size.bar - Look.hairline)
        }
        func thread(rightToLeft: Bool = false) -> Specimen {
            let owner = ThreadHeaderFacts(title: upload, parts: ThreadPart.offered(owner: true))
            let header = ThreadHeader(owner, status: Status(.working, stage: .inProgress), look: look, mono: mono)
            header.said = [ThreadState.working.said, BoardWords.staged(.inProgress, claimant: "Ada"), ChannelWords.agent("Claude", for: "Ada")].compactMap(\.self).joined(separator: " · ")
            let talk = conversation("", [
                .said(by: grace, at: "10:42", text: "The upload test failed again on main. Can someone look?", grouped: false),
                .said(by: claude, at: "10:44", text: answer, grouped: false),
                .mine(by: "Ada", at: "10:45", text: "Good, take the first. Run it ten times before you push.", sending: .sent, grouped: false),
            ], look: look, mono: mono, pose: Pose(width: filesThread - filesSide), put: { _ in }).view
            let left = Column(header, place: talk, look: look)
            let right = Column(side(.files), place: file(), look: look)
            return standing(rightToLeft ? "right to left: the thread with a file open beside it" : "the thread with a file open beside its conversation",
                            Halves(left, right, side: filesSide, look: look), width: filesThread, height: filesTall, rightToLeft: rightToLeft)
        }
        return [
            said("connecting: its first ticket asked", title: RunnerLine.connecting(to: "this thread’s computer")),
            said("its first ticket refused: why, with Try again", title: ThreadWords.filesRefused, body: "This thread's computer is stopped: start it to open its files.", again: true),
            computer("none yet: Start computer", .none(start: nil)),
            computer("starting", .starting),
            computer("stopped: Start computer, no ticket asked", .stopped(start: nil)),
            computer("failed: why, with Try again", .failed(reason: failedWhy, start: nil)),
            said("Sail not connected", title: ThreadWords.notConnected(.files, nil)),
            standing("the tree", Column(side(.files), place: tree(), look: look)),
            standing("a file over the tree: Preview | Raw, Show files, close", Column(side(.files), place: file(), look: look)),
            standing("narrow, in the conversation's place: the file under Back", Column(side(.files, inPlace: true), place: file(), look: look), width: ThreadPane.least),
            thread(),
            thread(rightToLeft: true),
        ]
    }
}

/// A header over what stands under it, as the thread's pane stacks them: the header `headed` tall, what is under it the rest, an
/// empty state centred there as the pane centres it.
@MainActor
private final class Column: NSView {
    let head: NSView, place: NSView, look: Look, headed: Double

    init(_ head: NSView, place: NSView, look: Look, headed: Double = ThreadHeaderMeasure.height) {
        self.head = head
        self.place = place
        self.look = look
        self.headed = headed
        super.init(frame: .zero)
        addSubview(place)
        addSubview(head)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override var isFlipped: Bool {
        true
    }

    override func layout() {
        super.layout()
        let width = Double(bounds.width), height = Double(bounds.height)
        head.frame = NSRect(x: 0, y: 0, width: width, height: headed)
        let under = NSRect(x: 0, y: headed, width: width, height: max(0, height - headed))
        if let state = place as? EmptyState { state.centre(in: under, widest: ChannelsView.cardWidth) } else { place.frame = under }
    }

    override func draw(_: NSRect) {
        NSColor(Tint(look.surface)).setFill()
        bounds.fill()
    }
}

/// The conversation and the pane beside it, the pane `side` wide at the trailing side with a hairline down its edge.
@MainActor
private final class Halves: NSView {
    let talk: NSView, beside: NSView, look: Look, side: Double

    init(_ talk: NSView, _ beside: NSView, side: Double, look: Look) {
        self.talk = talk
        self.beside = beside
        self.side = side
        self.look = look
        super.init(frame: .zero)
        addSubview(talk)
        addSubview(beside)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override var isFlipped: Bool {
        true
    }

    override func layout() {
        super.layout()
        let width = Double(bounds.width), height = Double(bounds.height), mirrored = userInterfaceLayoutDirection == .rightToLeft
        talk.frame = NSRect(x: mirrored ? side : 0, y: 0, width: width - side, height: height)
        beside.frame = NSRect(x: mirrored ? 0 : width - side, y: 0, width: side, height: height)
    }

    override func draw(_: NSRect) {
        NSColor(Tint(look.surface)).setFill()
        bounds.fill()
        NSColor(look.separator).setFill()
        let edge = userInterfaceLayoutDirection == .rightToLeft ? side - Look.hairline : Double(bounds.width) - side
        NSRect(x: edge, y: 0, width: Look.hairline, height: Double(bounds.height)).fill()
    }
}

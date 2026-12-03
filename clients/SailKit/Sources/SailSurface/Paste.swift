import SailTerminal

/// Where a pane's session runs: on this Mac, where a pasted file's own path names it, or on another
/// machine, where the file is uploaded first and the path it is stored at is pasted.
public enum PastePlace: Sendable {
    case thisMac
    case remote
}

/// One file or folder a paste or a drop names: where it is, and the bytes it holds itself (a
/// folder none: what it holds is counted by the runner, which bounds the drop).
public struct PastedFile: Equatable, Sendable {
    public var path: String
    public var size: Int64

    public init(path: String, size: Int64) {
        self.path = path
        self.size = size
    }
}

/// A pasteboard flavour the pane reads, in the order the writer listed it.
public enum PasteFlavor: Equatable, Sendable {
    case text
    case files([PastedFile])
    case image
    case richText
    /// A flavour the pane does not read.
    case other

    /// The flavour a pasteboard type names; its files are the app's to fill in.
    public init(type: String) {
        self =
            switch type {
            case "public.utf8-plain-text", "public.plain-text": .text
            case "public.file-url": .files([])
            case "public.png", "public.tiff", "public.jpeg", "public.heic": .image
            case "public.rtf", "public.html": .richText
            default: .other
            }
    }
}

/// What a paste or a drop does, from the first flavour its writer listed that the pane reads.
public enum PasteContent: Equatable, Sendable {
    /// The text flavour, pasted as today.
    case text
    /// The plain text of a rich text flavour, pasted.
    case plainText
    /// These local paths, escaped and space-joined with a space after, pasted as text.
    case paths(String)
    /// These files and folders, uploaded and their stored paths pasted.
    case upload([PastedFile])
    /// The image, written as a PNG (here) or uploaded as one (remote), and its path pasted.
    case image
    case refused(PasteRefusal)
    case nothing

    /// At most this many items in one paste or drop, as the person dropped them: a folder is one,
    /// whatever it holds.
    public static let mostFiles = 32
    /// At most this many bytes in one paste or drop.
    public static let mostBytes: Int64 = 256 << 20

    /// What `flavors`, in the writer's order, do in a pane at `place`.
    public static func classify(types flavors: [PasteFlavor], place: PastePlace) -> PasteContent {
        switch flavors.first(where: { $0 != .other }) {
        case .text: .text
        case .richText: .plainText
        case .image: .image
        case let .files(files): classify(files, place: place)
        case .other, nil: .nothing
        }
    }

    private static func classify(_ files: [PastedFile], place: PastePlace) -> PasteContent {
        if files.isEmpty { return .nothing }
        if files.count > mostFiles { return .refused(.tooMany(count: files.count)) }
        switch place {
        case .thisMac:
            return .paths(files.map { ShellEscape.escape($0.path) }.joined(separator: " ") + " ")
        case .remote:
            let bytes = files.reduce(Int64(0)) { $0 + $1.size }
            return bytes > mostBytes ? .refused(.tooLarge(bytes: bytes)) : .upload(files)
        }
    }
}

/// A paste or a drop refused before anything is sent.
public enum PasteRefusal: Equatable, Sendable {
    case tooMany(count: Int)
    case tooLarge(bytes: Int64)

    /// What the pane tells the person.
    public var sentence: String {
        switch self {
        case let .tooMany(count):
            "At most \(PasteContent.mostFiles) items are uploaded at once; these are \(count)."
        case let .tooLarge(bytes):
            "At most \(PasteContent.mostBytes >> 20) MB are uploaded at once; this is \((bytes + (1 << 20) - 1) >> 20) MB."
        }
    }
}

/// What a pane asks before it pastes text that could run: the program did not ask for pastes
/// (mode 2004), so each line may run as a command as it arrives.
public struct PasteQuestion: Equatable, Sendable {
    public let question: String
    public static let detail = "The program in this terminal did not ask for pastes, so each line may run as a command as it arrives."
    public static let action = "Paste"

    public init(lines: Int) {
        question = lines == 1 ? "Paste this line?" : "Paste \(lines) lines?"
    }

    public init(pasting text: String) {
        self.init(lines: Self.lines(in: text))
    }

    /// How many lines `text` pastes, a line ending in CR, LF or CR LF alike (each runs a command);
    /// a trailing line break ends the last line and starts none.
    public static func lines(in text: String) -> Int {
        let scalars = Array(text.unicodeScalars)
        let pairs = zip(scalars, scalars.dropFirst()).count { $0 == "\r" && $1 == "\n" }
        let breaks = scalars.count { $0 == "\r" || $0 == "\n" } - pairs
        return breaks + (scalars.last == "\r" || scalars.last == "\n" ? 0 : 1)
    }
}

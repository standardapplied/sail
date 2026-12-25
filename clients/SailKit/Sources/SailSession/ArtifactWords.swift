import Foundation
import SailAPI

/// The words an artifact is said in, each once: its kind's name, its size, the line under its title, and the words of its screens.
public enum ArtifactWords {
    /// The thread's artifacts' page: its title in the thread's More menu and its bar, and what it says with none.
    public static let title = "Artifacts", artifact = "Artifact"
    public static let none = "No artifacts yet"
    public static let noneWords = "What agents publish here shows up here."
    public static let cannotList = "Sail can’t list the artifacts"
    public static let readFailed = "The next artifacts did not load."
    /// A preview's states.
    public static let gone = "This artifact is gone"
    public static let goneWords = "It was deleted, or it is no longer yours to see."
    public static let cannotOpen = "Sail can’t open this artifact"
    public static let tooLarge = "Too large to preview"
    public static let download = "Download"
    public static let downloading = "Downloading"
    public static let noPreview = "Can’t preview this file"

    /// Under a text view that drew only the file's first `bytes`.
    public static func cut(_ bytes: Int) -> String {
        "Showing the first \(bytes / 1024) KB. Share it for the whole file."
    }
    /// The actions on an artifact, in its row's menu and its preview's bar.
    public static let open = "Open", share = "Share", copyLink = "Copy link", delete = "Delete"
    public static let deleteTitle = "Delete this artifact?"
    public static let deleteWords = "It goes for everyone who can see it. This cannot be undone."
    public static let cannotDelete = "Sail can’t delete this artifact"

    /// A kind's name, as a row's second line starts with it.
    public static func name(of kind: Open<Artifact.Kind>) -> String {
        guard case let .known(known) = kind else { return "File" }
        return switch known {
        case .doc: "Doc"
        case .sheet: "Sheet"
        case .slides: "Slides"
        case .pdf: "PDF"
        case .html: "Page"
        case .code: "Code"
        case .image: "Image"
        case .data: "Data"
        case .file: "File"
        }
    }

    /// A size as the line says it: bytes under a kilobyte, then KB and MB to one place below ten (decimal units, as Files says them).
    public static func size(_ bytes: Int) -> String {
        guard bytes >= 1000 else { return "\(max(bytes, 0)) bytes" }
        let (value, unit) = bytes >= 1_000_000 ? (Double(bytes) / 1_000_000, "MB") : (Double(bytes) / 1000, "KB")
        let rounded = value < 10 ? (value * 10).rounded() / 10 : value.rounded()
        let digits = rounded == rounded.rounded() ? String(Int(rounded)) : String(format: "%.1f", rounded)
        return "\(digits) \(unit)"
    }

    /// The line under an artifact's title: its kind, its size and who published it, by name.
    public static func detail(_ artifact: Artifact, by name: String?) -> String {
        [self.name(of: artifact.kind), size(artifact.sizeBytes), name].compactMap(\.self).joined(separator: " · ")
    }

    /// `text` as it may be drawn or spoken (``Shown/clean(_:)``); with nothing visible left it is "Untitled".
    public static func clean(_ text: String) -> String {
        let cleaned = Shown.clean(text)
        return cleaned.isEmpty ? untitled : cleaned
    }

    public static let untitled = "Untitled"

    /// A refused kind of file in plain words, as a sentence names it, and as a title.
    public static func name(of refused: ArtifactViewer.Refused) -> String {
        switch refused {
        case .profile: "configuration profile"
        case .workflow: "shortcut"
        case .app: "app package"
        case .program: "program"
        case .archive: "archive"
        case .calendar: "calendar file"
        case .contact: "contact card"
        case .pass: "pass"
        case .scene: "3D scene"
        case .webArchive: "web archive"
        case .appData: "app data file"
        }
    }

    public static func title(of refused: ArtifactViewer.Refused) -> String {
        let words = name(of: refused)
        return words.prefix(1).uppercased() + words.dropFirst()
    }

    /// The page of a file the app refuses to open, and the confirmation before it is shared.
    public static let notOpened = "Sail doesn’t open this kind of file."
    public static let shareTitle = "Share this file?", cancel = "Cancel"

    public static func shareWords(_ refused: ArtifactViewer.Refused) -> String {
        "An agent made this \(name(of: refused)). Open it only if you trust it."
    }
}

/// Words cleaned to be drawn or spoken (``clean(_:)``): what a row, a bar, a chip or a share takes, so an uncleaned title, label,
/// file name or snippet cannot be passed to one by mistake.
public struct Shown: Hashable, Sendable {
    public let text: String

    /// `raw` cleaned; with nothing visible left, "Untitled".
    public init(_ raw: String) {
        self.init(raw, otherwise: ArtifactWords.untitled)
    }

    /// `raw` cleaned; with nothing visible left, `otherwise`.
    public init(_ raw: String, otherwise: String) {
        let cleaned = Self.clean(raw)
        text = cleaned.isEmpty ? otherwise : cleaned
    }

    /// `text` as it may be drawn or spoken: the characters that reorder text (bidirectional embeddings, overrides, isolates and
    /// marks), every control and format character (zero-width ones, the soft hyphen, tag characters) and the blank-looking fillers
    /// taken out; every line break, paragraph separator and tab made a space; runs of spaces made one; trimmed. Nothing visible left,
    /// it is empty.
    ///
    /// Three format characters stay where writing needs them, and only there, so none can hide inside a word to spoof it: the zero-
    /// width joiner between two pictographs (a family's or a profession's emoji); the zero-width non-joiner between two characters of
    /// a script that joins its letters (Arabic and Persian, the Indic scripts); and tag characters inside an emoji tag sequence (a
    /// flag of a country's part: the black flag, tags, the cancel tag).
    public static func clean(_ text: String) -> String {
        let scalars = Array(text.unicodeScalars)
        var kept = String.UnicodeScalarView()
        var index = 0
        while index < scalars.count {
            let scalar = scalars[index], value = scalar.value
            if value == 0x1F3F4, let end = tagSequenceEnd(scalars, from: index + 1) {
                kept.append(contentsOf: scalars[index ... end])
                index = end + 1
                continue
            }
            defer { index += 1 }
            if scalar.properties.isWhitespace || value == 0x2028 || value == 0x2029 {
                if kept.last != " " { kept.append(" ") }
                continue
            }
            let next = index + 1 < scalars.count ? scalars[index + 1] : nil
            if value == 0x200D, let before = kept.last, let next, pictographic(before), pictographic(next) {
                kept.append(scalar)
                continue
            }
            if value == 0x200C, let before = kept.last, let next, joining(before), joining(next) {
                kept.append(scalar)
                continue
            }
            let reorders = (0x202A ... 0x202E).contains(value) || (0x2066 ... 0x2069).contains(value) || [0x200E, 0x200F, 0x061C].contains(value)
            let control = value < 0x20 || (0x7F ... 0x9F).contains(value)
            let invisible = (0x200B ... 0x200D).contains(value) || (0x2060 ... 0x2064).contains(value) || [0xFEFF, 0x00AD, 0x180E, 0x034F].contains(value)
                || (0xE0000 ... 0xE007F).contains(value) || [0x3164, 0x115F, 0x1160, 0x2800, 0xFFA0].contains(value)
            if reorders || control || invisible { continue }
            kept.append(scalar)
        }
        return String(kept).trimmingCharacters(in: .whitespaces)
    }

    /// Where an emoji tag sequence that starts after the black flag at `start` ends (its cancel tag), if it is one: one or more tags
    /// from space to tilde, then the cancel tag.
    private static func tagSequenceEnd(_ scalars: [Unicode.Scalar], from start: Int) -> Int? {
        var index = start
        while index < scalars.count, (0xE0020 ... 0xE007E).contains(scalars[index].value) { index += 1 }
        guard index > start, index < scalars.count, scalars[index].value == 0xE007F else { return nil }
        return index
    }

    /// A pictograph a joiner may join: an emoji outside ASCII (digits and `#` are emoji too), a skin tone, or the emoji presentation
    /// selector that dresses one.
    private static func pictographic(_ scalar: Unicode.Scalar) -> Bool {
        (scalar.properties.isEmoji && scalar.value > 0x7F) || scalar.value == 0xFE0F
    }

    /// A character of a script whose letters join, where a non-joiner keeps two apart: Arabic and its supplements and forms, and the
    /// Indic scripts from Devanagari to Malayalam and Sinhala.
    private static func joining(_ scalar: Unicode.Scalar) -> Bool {
        let value = scalar.value
        return (0x0600 ... 0x06FF).contains(value) || (0x0750 ... 0x077F).contains(value) || (0x08A0 ... 0x08FF).contains(value)
            || (0xFB50 ... 0xFDFF).contains(value) || (0xFE70 ... 0xFEFF).contains(value) || (0x0900 ... 0x0DFF).contains(value)
    }
}

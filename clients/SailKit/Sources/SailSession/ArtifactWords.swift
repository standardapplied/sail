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

    /// `text` as it may be drawn: the characters that reorder text (the bidirectional embeddings, overrides and isolates) and every
    /// control character taken out, a line break made a space, so a title or a label cannot pass itself off as something else.
    public static func clean(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.compactMap { scalar -> Unicode.Scalar? in
            if scalar == "\n" || scalar == "\r" || scalar == "\t" { return " " }
            let value = scalar.value
            let reorders = (0x202A ... 0x202E).contains(value) || (0x2066 ... 0x2069).contains(value) || value == 0x200E || value == 0x200F || value == 0x061C
            let control = value < 0x20 || (0x7F ... 0x9F).contains(value)
            return reorders || control ? nil : scalar
        }))
    }
}

import Foundation
import SailAPI

/// The words an artifact is said in, each once: its kind's name, its size, the line under its title, and the words of its screens.
public enum ArtifactWords {
    /// The thread's artifacts' page: its title in the thread's More menu and its bar, and what it says with none.
    public static let title = "Artifacts"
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
    public static let noPreview = "No preview for this file"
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

    /// The kind a file's name says, as the server infers it from the extension (`ArtifactKinds.inferKind`), for a reference that
    /// names an artifact the store does not hold.
    public static func kind(ofFile name: String) -> Artifact.Kind {
        let dot = name.lastIndex(of: ".")
        let ext = dot.map { name[name.index(after: $0)...].lowercased() } ?? ""
        switch ext {
        case "pdf": return .pdf
        case "xlsx", "csv", "tsv": return .sheet
        case "pptx": return .slides
        case "docx", "md", "markdown", "txt": return .doc
        case "html", "htm": return .html
        case "png", "jpg", "jpeg", "webp", "gif", "svg": return .image
        case "json", "yaml", "yml", "xml", "parquet": return .data
        case "java", "py", "ts", "tsx", "js", "jsx", "rs", "go", "swift", "sh", "sql", "css", "c", "cpp", "h": return .code
        default: return .file
        }
    }
}

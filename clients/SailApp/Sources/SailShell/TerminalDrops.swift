import AppKit
import SailControls
import SailFiles
import SailLook
import SailSurface
import SailTerminal

/// Files, folders and images dropped on a terminal or pasted into it with ⌘V. On a runner each goes
/// over the drop stream into the session's drops folder and its stored path is typed at the prompt
/// once it landed (``type(_:)``), so a program there can read it; on this Mac the paths themselves
/// are typed and nothing is copied. What the pasteboard's writer listed first that the pane can
/// paste decides (`PasteContent.classify`): an image, files, or text. A pasteboard with none of
/// them is said so in the tab's strip, never met with silence. While the keyboard is elsewhere
/// nothing is sent, and the strip says why.
extension TerminalPane {
    static let watching = "Take the keyboard to paste files."
    static let unreadable = "The image on the clipboard could not be read."
    static let nothing = "Nothing on the clipboard can be pasted here."
    /// The images ⌘V reads, as `PasteFlavor` names them.
    private static let images = ["public.png", "public.tiff", "public.jpeg", "public.heic"].map { NSPasteboard.PasteboardType($0) }

    func takeFiles() {
        registerForDraggedTypes([.fileURL])
        terminal.pasteTypes = [.string, .rtf, .fileURL] + (place.onRunner ? Self.images : [])
        terminal.takes = { [weak self] board in self?.take(board) ?? false }
    }

    /// Takes what `board` holds for a terminal, pasted with ⌘V or `dropped` on it: a drop is its
    /// files alone, whatever else its writer listed. Always true: nothing is left for the terminal
    /// to paste by itself.
    func take(_ board: NSPasteboard, dropped: Bool = false) -> Bool {
        let files = board.filePaths.map { PastedFile(path: $0, size: Self.size(of: $0)) }
        let text = dropped ? nil : Self.text(of: board)
        switch PasteContent.classify(types: dropped ? [.files(files)] : flavors(of: board, files, text: text), place: place.onRunner ? .remote : .thisMac) {
        case .text, .plainText:
            terminal.paste(text: text ?? "")
        case .nothing:
            onRefused(Self.nothing)
        case let .paths(paths):
            terminal.paste(text: paths)
        case let .upload(files):
            upload(files.map(\.path))
        case .image:
            if let shot = PastedImage.written(from: board) { upload([shot]) } else { onRefused(Self.unreadable) }
        case let .refused(refusal):
            onRefused(refusal.sentence)
        }
        return true
    }

    /// What `board` lists that this pane can paste, in its writer's order: its files, text only when
    /// some can be read as `text` (a browser's copied image lists its HTML first and no text), and
    /// an image only on a runner, where it can be stored for a program to read.
    private func flavors(of board: NSPasteboard, _ files: [PastedFile], text: String?) -> [PasteFlavor] {
        (board.types ?? []).map { type in
            switch PasteFlavor(type: type.rawValue) {
            case .files: .files(files)
            case .text, .richText: text == nil ? .other : .text
            case .image: place.onRunner ? .image : .other
            case .other: .other
            }
        }
    }

    /// The text `board` holds: its plain text, else what its RTF says. HTML is never read for text:
    /// reading it loads what it links to.
    private static func text(of board: NSPasteboard) -> String? {
        let text = board.string(forType: .string) ?? board.data(forType: .rtf).flatMap { NSAttributedString(rtf: $0, documentAttributes: nil)?.string }
        return text?.isEmpty == false ? text : nil
    }

    /// The stored paths of a drop that landed in this pane's session, pasted at its prompt.
    func type(_ paths: String) {
        guard keyboard.said == nil else { return onRefused(Self.watching) }
        terminal.paste(text: paths)
    }

    /// Whether `request` landed in this pane's session.
    func holds(_ request: DropRequest) -> Bool {
        request.target == .session(name) && place == .workspace(project: request.project, name: request.workspace)
    }

    private func upload(_ sources: [String]) {
        guard case let .workspace(project, workspace) = place else { return }
        guard keyboard.said == nil else { return onRefused(Self.watching) }
        onDrop(.terminal(project: project, workspace: workspace, session: name, sources: sources, taken: taken))
        taken += sources.count
    }

    /// The bytes a file holds itself; a folder, and what cannot be read, none: the runner counts a
    /// folder's and bounds the drop.
    private static func size(of path: String) -> Int64 {
        let values = try? URL(filePath: path).resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        return values?.isRegularFile == true ? Int64(values?.fileSize ?? 0) : 0
    }

    /// A drag holding `board` is over the pane, or (nil) no longer: files over a terminal whose
    /// session runs would be copied, and the pane's edge says so while they are.
    func drag(over board: NSPasteboard?) -> NSDragOperation {
        dropEdge.isHidden = terminal.inert || board?.filePaths.isEmpty != false
        return dropEdge.isHidden ? [] : .copy
    }

    override public func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        drag(over: sender.draggingPasteboard)
    }

    override public func draggingExited(_: (any NSDraggingInfo)?) {
        _ = drag(over: nil)
    }

    /// Asked as the drag moves: a session that ended meanwhile takes the edge away.
    override public func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        drag(over: sender.draggingPasteboard)
    }

    override public func draggingEnded(_: any NSDraggingInfo) {
        _ = drag(over: nil)
    }

    override public func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        _ = drag(over: nil)
        return take(sender.draggingPasteboard, dropped: true)
    }
}

/// An image on the pasteboard written as a PNG named `screenshot.png`, each in a folder of its own
/// under one only this person reads, which is emptied the first time a run of the app writes one: a
/// drop reads its file until it landed, and may be sent again.
enum PastedImage {
    private static let folder: URL = {
        let folder = FileManager.default.temporaryDirectory.appending(path: "sh.standardapplied.sail.paste")
        try? FileManager.default.removeItem(at: folder)
        return folder
    }()

    static func written(from board: NSPasteboard) -> String? {
        guard let png = board.data(forType: .png).flatMap({ $0.isEmpty ? nil : $0 }) ?? NSImage(pasteboard: board)?.tiffRepresentation.flatMap({ NSBitmapImageRep(data: $0)?.representation(using: .png, properties: [:]) }) else { return nil }
        let file = folder.appending(path: UUID().uuidString).appending(path: "screenshot.png")
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try png.write(to: file, options: .atomic)
        } catch {
            return nil
        }
        return file.path
    }
}

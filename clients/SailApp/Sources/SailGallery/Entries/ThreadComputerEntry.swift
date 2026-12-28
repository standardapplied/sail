import AppKit
import SailControls
import SailLook
import SailSession
import SailShell

/// What a thread's Terminal and Files say of its sandbox to its owner, in their place: none yet with Start sandbox, the start on its
/// way, refused in the server's words and not known; being made or started; stopped, in Files; failed, with why and Try Again, and
/// before why is read; right to left.
@MainActor
extension GalleryEntry {
    static let threadComputer = GalleryEntry(name: "thread-sandbox", title: "Thread sandbox", columns: 2, specimens: threadComputers)

    /// The width of the pane's place it is said in.
    static let computerWide = 520.0
    static let failedWhy = "Incus could not clone the channel's template: the storage pool is full."

    static func threadComputers(look: Look, mono _: LabelFont) -> [Specimen] {
        guard let titleFont = try? TitleFont(directory: Gallery.fonts) else { return [] }
        func said(_ label: String, _ said: SandboxSaid, in part: ThreadPart = .terminal, rightToLeft: Bool = false) -> Specimen {
            let state = said.state(in: part, look: look, titleFont: titleFont) {}
            state.setFrameSize(NSSize(width: computerWide, height: 0))
            let size = NSSize(width: computerWide, height: Double(state.intrinsicContentSize.height))
            return Specimen(label: label, view: state, size: size, rightToLeft: rightToLeft)
        }
        return [
            said("none: Start sandbox", .none(start: nil)),
            said("none: its start on its way", .none(start: .underWay)),
            said("none: its start refused, in the server's words", .none(start: .refused("You have 4 sandboxes running: “Build check”, “Build check”, “Build check” and 1 more. Stop one in its thread first."))),
            said("none: its start not known", .none(start: .unconfirmed("Sail could not reach the server."))),
            said("starting", .starting),
            said("stopped: Files offer Start sandbox", .stopped(start: nil), in: .files),
            said("failed: why, with Try again", .failed(reason: failedWhy, start: nil)),
            said("failed: why not read yet", .failed(reason: nil, start: nil), in: .files),
            said("right to left: failed", .failed(reason: failedWhy, start: nil), rightToLeft: true),
            said("right to left: starting", .starting, in: .files, rightToLeft: true),
        ]
    }
}

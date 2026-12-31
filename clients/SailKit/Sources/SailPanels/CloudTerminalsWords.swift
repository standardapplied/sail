import SailAPI
import SailDesign

/// The words of a sandbox in the Terminals list, each once: where it stands, whether it is kept, what may be asked of it, and the line
/// of what it was made from and where it is.
public enum CloudTerminalsWords {
    public static let stopped = SandboxPageWords.stopped, starting = "Starting…", kept = "Kept"
    public static let start = SandboxPageWords.start, keep = "Keep sandbox", stopKeeping = "Stop keeping"

    /// The button of `act`.
    public static func said(_ act: CloudTerminalsModel.Act) -> String {
        switch act {
        case .start: start
        case .keep: keep
        case .stopKeeping: stopKeeping
        }
    }

    /// Where a sandbox stands while it does not run, `starting` once the person asked it; nil while it runs. A word this app does not
    /// know is said as it reads.
    static func standing(_ state: Open<ChannelThread.Computer.State>, starting asked: Bool) -> String? {
        if asked { return starting }
        return switch state {
        case .known(.running), .known(.none): nil
        case .known(.starting): starting
        case .known(.stopped): stopped
        case .known(.failed): ThreadWords.couldNotStart
        case let .unknown(word): FoundationWords.told(word)
        }
    }

    /// "acme · This server"; the one part known; nil for neither.
    static func place(template: String?, host: String?) -> String? {
        let parts = [template, host].compactMap(\.self).filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: FoundationWords.between)
    }
}

import SailTerminalWire

/// Where a session's shell is, as this client learns it: what the shell says (OSC 7) and what its host reads (SAILPT10 `Cwd`,
/// I22), the later of the two. The one place the app asks for the host's `Cwd` and takes it from. A host sends `Cwd` only to a
/// client whose attach says it reads it (I24), and a host from before `Cwd` sends none, so a shell that says none is followed
/// nowhere there.
public enum SessionFolder {
    /// What every attach says this client reads (`Attach.reads`): the host's `Cwd` and `Program`.
    public static let reads = [Frame.readCwd, Frame.readProgram]

    /// The folder `event` tells the session's shell is in, as it was told: a shell's OSC 7 report or the host's absolute path.
    public static func told(by event: SessionEvent) -> String? {
        switch event {
        case let .screen(.workingDirectory(folder)), let .cwd(folder): folder
        default: nil
        }
    }
}

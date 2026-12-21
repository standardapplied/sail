#if LOCAL_HOST
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

/// Where this machine's own terminal host listens.
extension HostAddress {
    /// The longest socket path the local host binds (macOS's `sun_path` less what the JDK keeps).
    public static let longestSocketPath = 102

    /// The pid of the process listening at this unix socket, nil for TCP or when none listens.
    public func listenerPID(timeout: Int = 1) -> Int32? {
        guard case .unix = self else { return nil }
        return (try? Socket.connect(to: self, timeout: timeout))?.peerPID
    }

    /// This account's own host: `~/.sail/local/pty.sock` in the home the account database names,
    /// where `sail _pty-host --local` serves, never `$HOME`.
    public static func local() throws(TerminalError) -> HostAddress {
        try local(home: try accountHome())
    }

    /// The local host's socket under `home`.
    public static func local(home: String) throws(TerminalError) -> HostAddress {
        let path = (home.hasSuffix("/") ? String(home.dropLast()) : home) + "/.sail/local/pty.sock"
        guard path.utf8.count <= longestSocketPath else {
            throw .badAddress("this machine's terminal host would listen at \(path), \(path.utf8.count) bytes, over the \(longestSocketPath) a socket path may take")
        }
        return .unix(path: path)
    }

    private static func accountHome() throws(TerminalError) -> String {
        var entry = passwd()
        var found: UnsafeMutablePointer<passwd>?
        var buffer = [CChar](repeating: 0, count: 16 * 1024)
        let result = getpwuid_r(getuid(), &entry, &buffer, buffer.count, &found)
        guard result == 0, found != nil, let home = entry.pw_dir else {
            throw .badAddress("the account database names no home for user \(getuid())")
        }
        return String(cString: home)
    }
}
#endif

#if LOCAL_HOST
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

/// The one place the client starts a process. The child holds its three standard descriptors as
/// they are given and nothing else of this process (`POSIX_SPAWN_CLOEXEC_DEFAULT` on Darwin,
/// `posix_spawn_file_actions_addclosefrom_np`, glibc 2.34 and later, on Linux), whether or not a
/// descriptor was marked close-on-exec; it starts with no signal blocked and every signal's default
/// action.
public enum Spawn {
    /// Where one of a child's standard descriptors goes.
    public enum Standard: Sendable {
        case null
        /// A descriptor of this process, above the standard three.
        case descriptor(Int32)
        /// A file written from its start, emptied first, and created for this account alone.
        case file(String)
    }

    /// Starts `executable` with `arguments` and this process's environment: its pid.
    public static func process(
        _ executable: String, _ arguments: [String], input: Standard = .null, output: Standard = .null, errors: Standard = .null,
        newSession: Bool = false
    ) throws(SpawnRefused) -> pid_t {
        #if canImport(Darwin)
        var actions: posix_spawn_file_actions_t?
        var attributes: posix_spawnattr_t?
        #else
        var actions = posix_spawn_file_actions_t()
        var attributes = posix_spawnattr_t()
        #endif
        try made(posix_spawn_file_actions_init(&actions))
        defer { posix_spawn_file_actions_destroy(&actions) }
        try made(posix_spawnattr_init(&attributes))
        defer { posix_spawnattr_destroy(&attributes) }
        for (target, standard) in [(Int32(0), input), (1, output), (2, errors)] {
            switch standard {
            case .null: try made(posix_spawn_file_actions_addopen(&actions, target, "/dev/null", O_RDWR, 0))
            case let .descriptor(descriptor) where descriptor > 2: try made(posix_spawn_file_actions_adddup2(&actions, descriptor, target))
            case let .descriptor(descriptor): throw SpawnRefused("descriptor \(descriptor) is one of the child's own standard three")
            case let .file(path): try made(posix_spawn_file_actions_addopen(&actions, target, path, O_WRONLY | O_CREAT | O_TRUNC | O_APPEND, 0o600))
            }
        }
        var flags = POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF | (newSession ? setSession : 0)
        #if canImport(Darwin)
        flags |= POSIX_SPAWN_CLOEXEC_DEFAULT
        #else
        try made(posix_spawn_file_actions_addclosefrom_np(&actions, 3))
        #endif
        var none = sigset_t(), all = sigset_t()
        guard sigemptyset(&none) == 0, sigfillset(&all) == 0 else { throw SpawnRefused(code: errno) }
        try made(posix_spawnattr_setsigmask(&attributes, &none))
        try made(posix_spawnattr_setsigdefault(&attributes, &all))
        try made(posix_spawnattr_setflags(&attributes, Int16(flags)))
        let words: [UnsafeMutablePointer<CChar>?] = ([executable] + arguments).map { strdup($0) } + [nil]
        defer { words.forEach { free($0) } }
        var pid: pid_t = 0
        try made(posix_spawn(&pid, executable, &actions, &attributes, words, environ))
        return pid
    }

    private static func made(_ code: Int32) throws(SpawnRefused) {
        guard code == 0 else { throw SpawnRefused(code: code) }
    }

    #if canImport(Darwin)
    private static let setSession = POSIX_SPAWN_SETSID
    #else
    /// glibc's `POSIX_SPAWN_SETSID` (2.26 and later), which its Swift module does not declare
    /// without `_GNU_SOURCE`.
    private static let setSession: Int32 = 0x80
    #endif
}

/// Why a process could not be started.
public struct SpawnRefused: Error, CustomStringConvertible {
    public let description: String

    init(_ description: String) {
        self.description = description
    }

    init(code: Int32) {
        description = String(cString: strerror(code))
    }
}
#endif

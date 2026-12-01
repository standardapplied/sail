#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

/// The one place SailKit and the app make a descriptor, each close-on-exec from the moment it is
/// returned, so no process this one starts holds a connection or a listener of it: a child's copy
/// would keep a port listening, or a connection open, after this process closed its own. Linux sets
/// the flag on the call that makes a socket. Darwin has no such call, and Glibc's Swift module
/// declares neither `accept4` nor `pipe2` (they need `_GNU_SOURCE`), so those set it on the next
/// call; ``Spawn``, which gives a child only what it names, closes that window for every process
/// the client starts.
public enum Descriptors {
    /// A stream socket of `family`; -1 with `errno` set when none is made.
    public static func socket(_ family: Int32) -> Int32 {
        #if canImport(Glibc)
        Glibc.socket(family, Int32(SOCK_STREAM.rawValue | SOCK_CLOEXEC.rawValue), 0)
        #else
        closingOnExec(Darwin.socket(family, SOCK_STREAM, 0))
        #endif
    }

    /// The next connection `listener` takes; -1 with `errno` set when none is taken.
    public static func accept(_ listener: Int32) -> Int32 {
        #if canImport(Glibc)
        closingOnExec(Glibc.accept(listener, nil, nil))
        #else
        closingOnExec(Darwin.accept(listener, nil, nil))
        #endif
    }

    /// A pipe's two ends; nil with `errno` set when none is made.
    public static func pipe() -> (read: Int32, write: Int32)? {
        var ends: [Int32] = [-1, -1]
        #if canImport(Glibc)
        guard Glibc.pipe(&ends) == 0 else { return nil }
        #else
        guard Darwin.pipe(&ends) == 0 else { return nil }
        #endif
        let read = closingOnExec(ends[0]), write = closingOnExec(ends[1])
        guard read >= 0, write >= 0 else {
            if read >= 0 { close(read) }
            if write >= 0 { close(write) }
            return nil
        }
        return (read, write)
    }

    private static func closingOnExec(_ descriptor: Int32) -> Int32 {
        guard descriptor >= 0 else { return descriptor }
        guard fcntl(descriptor, F_SETFD, FD_CLOEXEC) == 0 else {
            let reason = errno
            close(descriptor)
            errno = reason
            return -1
        }
        return descriptor
    }
}

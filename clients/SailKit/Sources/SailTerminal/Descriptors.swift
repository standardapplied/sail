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
        watched(made(family), as: "Descriptors.socket(\(family))")
    }

    private static func made(_ family: Int32) -> Int32 {
        #if canImport(Glibc)
        Glibc.socket(family, Int32(SOCK_STREAM.rawValue | SOCK_CLOEXEC.rawValue), 0)
        #else
        closingOnExec(Darwin.socket(family, SOCK_STREAM, 0))
        #endif
    }

    /// The next connection `listener` takes; -1 with `errno` set when none is taken.
    public static func accept(_ listener: Int32) -> Int32 {
        watched(taken(listener), as: "Descriptors.accept(\(listener))")
    }

    private static func taken(_ listener: Int32) -> Int32 {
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
            if read >= 0 { _ = closeRaw(read) }
            if write >= 0 { _ = closeRaw(write) }
            return nil
        }
        return (watched(read, as: "Descriptors.pipe read end"), watched(write, as: "Descriptors.pipe write end"))
    }

    /// `descriptor` closed by `label`, and nothing else: the kit's one close. In a test run, a
    /// number that is no longer what the kit made is left open and reported (``DescriptorWatch``).
    package static func close(_ descriptor: Int32, as label: String) {
        guard DescriptorWatch.current?.closing(descriptor, as: label) ?? true else { return }
        if closeRaw(descriptor) != 0 { DescriptorWatch.current?.failedToClose(descriptor, as: label) }
    }

    /// A descriptor made some other way, such as by `socketpair`, taken into the kit's care.
    package static func adopt(_ descriptor: Int32, as label: String) {
        _ = watched(descriptor, as: label)
    }

    private static func watched(_ descriptor: Int32, as label: String) -> Int32 {
        if descriptor >= 0 { DescriptorWatch.current?.opened(descriptor, as: label) }
        return descriptor
    }

    private static func closeRaw(_ descriptor: Int32) -> Int32 {
        #if canImport(Glibc)
        Glibc.close(descriptor)
        #else
        Darwin.close(descriptor)
        #endif
    }

    private static func closingOnExec(_ descriptor: Int32) -> Int32 {
        guard descriptor >= 0 else { return descriptor }
        guard fcntl(descriptor, F_SETFD, FD_CLOEXEC) == 0 else {
            let reason = errno
            _ = closeRaw(descriptor)
            errno = reason
            return -1
        }
        return descriptor
    }
}

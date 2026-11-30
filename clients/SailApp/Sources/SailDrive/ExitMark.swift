import Darwin
import Foundation

/// The file a clean exit leaves, as a C string the runtime's exit handler can open.
private nonisolated(unsafe) var exitMark: UnsafeMutablePointer<CChar>?
/// The file a signal that ends the process leaves, holding its number, as a C string its handler
/// can open.
private nonisolated(unsafe) var signalMark: UnsafeMutablePointer<CChar>?

/// The signals that end a process by default without a crash report, which nothing else in the
/// app handles: one that ends the drive mid-run is named by its mark.
private let ending = [SIGHUP, SIGINT, SIGQUIT, SIGALRM, SIGTERM, SIGXCPU, SIGXFSZ, SIGUSR1, SIGUSR2]

/// A file the C runtime writes as the process exits cleanly (`exit`, which AppKit calls once it
/// has terminated), and that a crash or a hang never writes. `ci/drive` reads its absence as a
/// crash or a hang at quit, which a report written before quitting cannot show. Beside it, a
/// signal that ends the process leaves `signal`, its number, so an app gone mid-drive with no
/// crash report says what ended it; only SIGKILL leaves neither.
enum ExitMark {
    /// Has a clean exit leave `file`, and an ending signal `signal` beside it, removing the ones an
    /// earlier run left.
    static func arm(at file: URL) {
        let signalled = file.deletingLastPathComponent().appending(path: "signal")
        unlink(file.path)
        unlink(signalled.path)
        exitMark = strdup(file.path)
        signalMark = strdup(signalled.path)
        atexit {
            guard let path = exitMark else { return }
            _ = close(open(path, O_CREAT | O_WRONLY | O_TRUNC | O_CLOEXEC, 0o644))
        }
        for number in ending {
            signal(number) { number in
                if let path = signalMark {
                    let fd = open(path, O_CREAT | O_WRONLY | O_TRUNC | O_CLOEXEC, 0o644)
                    var digits: (UInt8, UInt8, UInt8) = (UInt8(48 + number / 10), UInt8(48 + number % 10), 10)
                    _ = withUnsafeBytes(of: &digits) { write(fd, $0.baseAddress, 3) }
                    close(fd)
                }
                signal(number, SIG_DFL)
                raise(number)
            }
        }
    }
}

#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif
import Foundation

/// Where a call was made, kept as its return addresses and named only when asked. Taking the
/// addresses costs microseconds; naming them searches a symbol table for each frame, milliseconds a
/// stack in a test bundle, which over the thousands of descriptors a test run makes and closes was
/// half a minute of a core and, taken under the locks a close holds, kept every other close waiting.
struct CallStack: Sendable {
    private let addresses: [UInt]

    static func here() -> CallStack {
        CallStack(addresses: Thread.callStackReturnAddresses.map(\.uintValue))
    }

    /// One line a frame, as `Thread.callStackSymbols` writes them; the bare addresses when the C
    /// library cannot name them.
    var named: String {
        let frames = addresses.map { UnsafeMutableRawPointer(bitPattern: $0) }
        guard let names = Self.naming?(frames, Int32(frames.count)) else { return addresses.map { "0x" + String($0, radix: 16) }.joined(separator: "\n") }
        defer { free(names) }
        return frames.indices.map { names[$0].map { String(cString: $0) } ?? "?" }.joined(separator: "\n")
    }

    private typealias Naming = @convention(c) (UnsafePointer<UnsafeMutableRawPointer?>?, Int32) -> UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?
    #if canImport(Glibc)
    /// glibc's `backtrace_symbols`, which its Swift module does not declare.
    private static let naming = dlsym(nil, "backtrace_symbols").map { unsafeBitCast($0, to: Naming.self) }
    #else
    private static let naming: Naming? = backtrace_symbols
    #endif
}

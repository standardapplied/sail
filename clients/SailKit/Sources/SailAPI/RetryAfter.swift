import Foundation

/// How long a server asks to be waited for (`Retry-After`, in seconds): one reading for every call and the event stream, no
/// longer than a minute, whatever it says.
package enum RetryAfter {
    /// The longest a stream or a server may make this client wait before it asks again.
    package static let longest = Duration.seconds(60)

    /// The seconds the header says, or nil when it says none, a date, or a number that is not one.
    package static func seconds(_ header: String?) -> Int? {
        header.flatMap { Int($0) }
    }

    package static func duration(_ header: String?) -> Duration? {
        seconds(header).map { bounded(.seconds($0)) }
    }

    /// `wait`, never negative and never longer than a stream or a server may ask for.
    package static func bounded(_ wait: Duration) -> Duration {
        Swift.min(Swift.max(wait, .zero), longest)
    }
}

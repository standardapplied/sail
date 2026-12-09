#if HAS_SQLITE
import Foundation
import SailAPI

extension SailError {
    /// Whether the call the engine made may be asked again later and answer otherwise: the server could not be reached, failed
    /// without words (5xx, or 429) or said in words that it is the server's own trouble. The refusals the routes the engine calls can
    /// answer in the server's own account are those two codes: `rate_limited` (429; `RateLimitGate.charge` for any request, and
    /// `StreamHub` for the stream) and `internal` (500; `LocalApiRouter` for any exception it did not expect). Any other refusal,
    /// whatever its status, is the server's final word on that request.
    var isTransientForTheEngine: Bool {
        switch self {
        case .unreachable: true
        case let .unexpected(_, status): status == 429 || status >= 500
        case let .refused(refusal): refusal.code == .known(.rateLimited) || refusal.code == .known(.internal)
        default: false
        }
    }

    /// How long the server asked to be waited for, when the answer said so.
    var askedToWait: Duration? {
        if case let .refused(refusal) = self { refusal.retryAfter.map { RetryAfter.bounded(.seconds($0)) } } else { nil }
    }
}
#endif

/// What became of a write that failed, of a task or an inbox item: refused, in the server's words, and nothing made; or not known,
/// the server may have made it.
public enum WriteOutcome: Equatable, Sendable {
    case refused(String)
    case unconfirmed
}

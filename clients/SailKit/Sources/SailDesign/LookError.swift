public enum LookError: Error, Equatable, CustomStringConvertible {
    case missing(String)

    public var description: String {
        switch self {
        case let .missing(what): what
        }
    }
}

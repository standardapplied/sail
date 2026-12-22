import SailAPI

/// A kind of notification that carries buttons, and the buttons (WIRE.md section 4zd): a fixed choice of an agent's ask, answered from
/// the notification itself. The system takes a category's buttons at launch, before any push, so they are the two the server names,
/// not built from one push's `options`: a push whose `options` offer fewer than its category's buttons does not answer by the others
/// (``answer(action:for:)``).
public struct PushCategory: Equatable, Sendable {
    public struct Action: Equatable, Sendable {
        /// The decision it makes, as the wire names it: also the button's identifier.
        public let id: String
        public let title: String
        /// Whether the system asks the person to unlock the device first: every answer does, so none is ever attempted with the vault locked.
        public let needsUnlock: Bool
        public let isDestructive: Bool
    }

    public let id: String
    public let actions: [Action]

    private static let allow = Action(id: ChatDecision.allow.rawValue, title: "Allow", needsUnlock: true, isDestructive: false)
    private static let allowAlways = Action(id: ChatDecision.allowAlways.rawValue, title: "Allow always", needsUnlock: true, isDestructive: false)
    private static let deny = Action(id: ChatDecision.deny.rawValue, title: "Deny", needsUnlock: true, isDestructive: true)

    /// `aps.category` when the ask offers allow always.
    public static let approval = PushCategory(id: "SAIL_APPROVAL", actions: [allow, allowAlways, deny])
    /// `aps.category` when the ask offers choices without it.
    public static let choices = PushCategory(id: "SAIL_ASK_CHOICES", actions: [allow, deny])
    public static let all = [approval, choices]

    /// The answer button `action` of a notification with `payload` makes: its decision, as the ask's own write sends it, or none where the
    /// ask does not offer that decision (the server refuses a decision the request does not offer) or the button is not a decision.
    public static func answer(action: String, for payload: PushPayload) -> ChatAnswer? {
        guard payload.options.contains(action) else { return nil }
        return switch ChatDecision(rawValue: action) {
        case .allow: .allow
        case .allowAlways: .allowAlways
        case .deny: .deny(nil)
        case .answer, nil: nil
        }
    }
}

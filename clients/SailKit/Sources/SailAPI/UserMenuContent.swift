import Foundation

/// What the user menu says and offers, from what the account knows: who is signed in (the name
/// the server gives, else the handle), `@handle · Role`, whether the control plane answers, and
/// what can be done there. It never names the control plane: its address is the Account view's.
/// Nothing a person reads names a command or a route.
public struct UserMenuContent: Equatable, Sendable {
    /// Whether the control plane answers: as it last answered, reconnecting while it is asked
    /// again after not answering.
    public enum Plane: Equatable, Sendable {
        case connected, reconnecting, unreachable

        /// As it last answered: out of reach, reconnecting while it is asked again; else connected.
        public init(unreachable: Bool, refreshing: Bool) {
            self = unreachable ? (refreshing ? .reconnecting : .unreachable) : .connected
        }
    }

    /// What the menu offers, in its order; Appearance is offered whoever is signed in.
    public enum Item: String, Equatable, Sendable, CaseIterable {
        case account = "Account", changeServer = "Change Server", signOut = "Sign Out", signIn = "Sign In"

        /// The key that chooses it with ⌘ from anywhere.
        public var key: String? {
            self == .account ? "," : nil
        }

        /// Whether choosing it leaves the control plane: such items stand together, apart, at the
        /// menu's foot.
        public var leaves: Bool {
            self == .changeServer || self == .signOut
        }
    }

    /// The disc beside the name: the person's initial, or a person's outline when no one is signed in.
    public enum Disc: Equatable, Sendable {
        case initial(String), person
    }

    public let name: String
    public let disc: Disc?
    /// `@handle` and the role when someone is signed in.
    public let detail: String?
    public let plane: Plane?
    public let items: [Item]

    /// No one signed in.
    public static let signedOut = Self(name: "Not signed in", disc: .person, detail: nil, plane: nil, items: [.signIn])

    /// Who is signed in not yet known: the app is asking, and the ways out are offered meanwhile.
    public static let checking = Self(name: "Checking", disc: nil, detail: nil, plane: nil, items: [.changeServer, .signOut])

    /// Signed in as `handle`; `whoami` as it last answered, `unreachable` when the control plane
    /// last did not answer, `refreshing` while it is asked again. Change Server is offered while
    /// the control plane does not answer.
    public static func signedIn(handle: String, whoami: Whoami?, unreachable: Bool, refreshing: Bool) -> Self {
        let name = [whoami?.displayName, whoami?.name].compactMap { $0 }.first { !$0.isEmpty } ?? handle
        let role = whoami.flatMap { whoami -> String? in
            guard case let .known(role) = whoami.role else { return nil }
            return role.rawValue.prefix(1).uppercased() + role.rawValue.dropFirst()
        }
        let plane = Plane(unreachable: unreachable, refreshing: refreshing)
        return Self(
            name: name, disc: name.first.map { .initial(String($0).uppercased()) },
            detail: "@\(handle)" + (role.map { " · \($0)" } ?? ""), plane: plane, items: plane == .connected ? [.account, .signOut] : [.account, .changeServer, .signOut]
        )
    }
}

/// How the app looks on this Mac: light, dark, or the Mac's own (Auto), kept in this Mac's
/// defaults and never sent anywhere.
public enum Appearance: String, CaseIterable, Sendable {
    case light, dark, auto

    public static let key = "appearance"

    public var said: String {
        rawValue.prefix(1).uppercased() + rawValue.dropFirst()
    }

    /// The choice kept in `defaults`; Auto until one is made, or for a value it does not know.
    public static func stored(in defaults: UserDefaults) -> Self {
        defaults.string(forKey: key).flatMap(Self.init(rawValue:)) ?? .auto
    }

    public func store(in defaults: UserDefaults) {
        defaults.set(rawValue, forKey: Self.key)
    }
}

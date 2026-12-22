import Foundation

/// The words the person has typed and not sent, one place for the whole session: a thread, a sub-thread over it and a new thread
/// all read and write the same drafts, so none overwrites another's. A draft belongs to the person at their server (``scope``), is
/// written to the defaults one entry at a time (never the whole set), and is let go with the session at sign-out (``removeAll()``).
/// None is kept once it is empty; at most ``most`` are kept, the oldest let go first.
@MainActor
public final class SessionDrafts {
    public static let most = 50
    private static let prefix = "phone.draft."
    private static let indexPrefix = "phone.drafts.index."

    private let defaults: UserDefaults?
    private let scope: @MainActor () -> String?
    /// What is held, by key: loaded from the defaults as each is first asked for.
    private var words: [String: String] = [:]
    /// Keys not written to the defaults (a draft the launch put in the composer).
    private var transient: Set<String> = []
    private var order: [String]?

    /// `scope` names whose drafts these are (the server and the person); nil while that is not known, when drafts are held in memory
    /// alone. `defaults` nil keeps nothing past the session.
    public init(defaults: UserDefaults? = .standard, scope: @escaping @MainActor () -> String?) {
        self.defaults = defaults
        self.scope = scope
    }

    /// The key a new thread's draft is kept under for `channel` (none: before a channel is picked).
    public static func newThread(in channel: String?) -> String {
        "\u{0}new:" + (channel ?? "")
    }

    /// What was typed under `key` and not sent.
    public func draft(for key: String) -> String? {
        if let held = words[key] { return held }
        guard let defaults, let scope = scope(), let kept = defaults.string(forKey: Self.prefix + scope + "." + key) else { return nil }
        words[key] = kept
        return kept
    }

    /// Keeps `text` under `key`; no words at all keeps nothing. `persist` false holds it for this launch alone.
    public func keep(_ text: String, for key: String, persist: Bool = true) {
        guard text.contains(where: { !$0.isWhitespace }) else { return drop(key) }
        guard draft(for: key) != text else { return }
        words[key] = text
        if !persist {
            transient.insert(key)
            return
        }
        transient.remove(key)
        guard let defaults, let scope = scope() else { return }
        defaults.set(text, forKey: Self.prefix + scope + "." + key)
        var keys = index(defaults, scope)
        keys.removeAll { $0 == key }
        keys.append(key)
        while keys.count > Self.most {
            let old = keys.removeFirst()
            words[old] = nil
            defaults.removeObject(forKey: Self.prefix + scope + "." + old)
        }
        order = keys
        defaults.set(keys, forKey: Self.indexPrefix + scope)
    }

    /// Lets go of the draft under `key`: it was sent.
    public func drop(_ key: String) {
        let had = words.removeValue(forKey: key) != nil
        transient.remove(key)
        guard let defaults, let scope = scope() else { return }
        let held = defaults.object(forKey: Self.prefix + scope + "." + key) != nil
        guard had || held else { return }
        defaults.removeObject(forKey: Self.prefix + scope + "." + key)
        var keys = index(defaults, scope)
        keys.removeAll { $0 == key }
        order = keys
        defaults.set(keys, forKey: Self.indexPrefix + scope)
    }

    /// Every draft of this person's, held and kept: the session ends.
    public func removeAll() {
        words = [:]
        transient = []
        order = nil
        guard let defaults, let scope = scope() else { return }
        for key in index(defaults, scope) { defaults.removeObject(forKey: Self.prefix + scope + "." + key) }
        defaults.removeObject(forKey: Self.indexPrefix + scope)
    }

    /// How many are kept in the defaults for this person.
    public var count: Int {
        guard let defaults, let scope = scope() else { return words.count }
        return index(defaults, scope).count
    }

    private func index(_ defaults: UserDefaults, _ scope: String) -> [String] {
        order ?? defaults.stringArray(forKey: Self.indexPrefix + scope) ?? []
    }
}

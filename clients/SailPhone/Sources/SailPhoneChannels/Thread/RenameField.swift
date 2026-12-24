import SailSession

/// What a thread's rename field holds and what Save does with it, pure. Until the person types, the field follows the title (the
/// thread's, or the one a rename of theirs on its way asks), so a title someone else gave the thread meanwhile is never sent back
/// over theirs; words the person has not typed are never sent. Typed words are kept, through a refusal too, until the sheet goes.
struct RenameField: Equatable {
    /// What Save does: nothing while a rename is on its way; the sheet goes where the words would change nothing; else the words go.
    enum Save: Equatable {
        case wait
        case close
        case send(String)
    }

    private(set) var words: String
    /// The person typed in it.
    private(set) var edited: Bool

    /// The field holding `title`, following it until the person types.
    init(title: String) {
        words = title
        edited = false
    }

    /// The field holding `typed`, as the person's own words.
    init(typed: String) {
        words = typed
        edited = true
    }

    /// The person typed `typed`.
    mutating func type(_ typed: String) {
        guard typed != words else { return }
        words = typed
        edited = true
    }

    /// The title is now `title`: the field holds it, unless the person typed.
    mutating func follow(_ title: String) {
        if !edited { words = title }
    }

    /// What Save does with the words, the title being `title` and a rename of the person's being on its way or not.
    func save(title: String, underWay: Bool) -> Save {
        if underWay { return .wait }
        guard edited, SessionStore.title(renaming: words) != SessionStore.title(renaming: title) else { return .close }
        return .send(words)
    }
}

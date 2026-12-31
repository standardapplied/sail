import Foundation
import SailAPI

/// What the person may do to a skill, as their sign-in says (``AgentsStanding``) and WIRE.md 4p, 4x and 4zzd AE4 gate it: a company
/// skill is made, changed, rolled back and deleted by an admin alone (`Gate.PEOPLE`), and attached to a channel by anyone who writes
/// (`Gate.MEMBERSHIP_WRITES`); a person's own is theirs to change, never attached and never every channel's. A viewer may do nothing.
public struct SkillMay: Equatable, Sendable {
    /// Make, change, roll back and delete it.
    public let writes: Bool
    /// Attach it to a channel (a company skill alone).
    public let attaches: Bool
    /// Say whether every channel takes it (a company skill alone, an admin's).
    public let everyChannel: Bool

    public init(_ scope: SkillScope, standing: AgentsStanding) {
        let writer = standing.writes && standing.unread == nil
        switch scope {
        case .company:
            writes = writer && standing.admin
            attaches = writer
            everyChannel = writes
        case .personal:
            writes = writer
            attaches = false
            everyChannel = false
        }
    }
}

/// A skill as the form compares it: its name, its line, its Markdown and whether every channel takes it, and the version, the time
/// and the person of its last write, which say whether a skill told later is newer than this.
public struct SkillValues: Equatable, Sendable {
    public var name: String
    public var description: String
    public var content: String
    public var autoAttach: Bool
    public let slug: String
    public let version: Int?
    public let updatedAt: Date?
    public let updatedBy: String?
    public let updatedByName: String?

    public init(_ skill: Skill) {
        name = skill.name
        description = skill.description ?? ""
        content = skill.content ?? ""
        autoAttach = skill.autoAttach
        slug = skill.slug
        version = skill.version
        updatedAt = skill.updatedAt
        updatedBy = skill.updatedBy
        updatedByName = skill.updatedByName
    }

    /// A new skill's: nothing typed.
    static let blank = SkillValues(name: "", description: "", content: "", autoAttach: false)

    private init(name: String, description: String, content: String, autoAttach: Bool) {
        self.name = name
        self.description = description
        self.content = content
        self.autoAttach = autoAttach
        slug = ""
        version = nil
        updatedAt = nil
        updatedBy = nil
        updatedByName = nil
    }

    /// Whether `other` was written after this: by its time where both carry one, else by its version.
    func older(than other: SkillValues) -> Bool {
        Skill.later(other.updatedAt, other.version, than: updatedAt, version)
    }
}

/// Someone else's write of the skill the person has open, over changes of their own to the same parts or a save refused for it
/// (WIRE.md 4zze AH5): who wrote it, by name where the server gives one, and the skill as they left it, to look at before the person
/// saves over it.
public struct SkillNotice: Equatable, Sendable {
    public let who: String?
    public let theirs: SkillValues
    /// The write was the person's own, from another device.
    public let mine: Bool

    /// "Ada Lovelace changed this skill."; "You changed this skill on another device." for the person's own.
    public var words: String {
        SkillForm.words(by: who, mine: mine)
    }
}

/// One skill's form, new or open (drawing `SkillEdit`, WIRE.md 4zzd AE4), the one model both apps draw: what the person typed against
/// the skill as last read, what may be saved, what a save sends, a refusal on the part it is about, and someone else's write told.
///
/// Its Markdown is kept as the editor gives it: typing marks it touched (a flag, never a compare of the whole text), and a save sends it
/// only where it is not the skill's own bytes, so nothing the person did not touch changes. A change of an open skill sends only the
/// parts changed, over the version it last read, so the server refuses it (`409`) where someone else wrote since. A slug is made from the name of a new skill and never changed after (WIRE.md does
/// not say it may be). Where someone else wrote the skill meanwhile, what the person did not change takes their write at once, and
/// where they changed the same part the notice says who and the person's words stay; a save then replaces their change only once the
/// person says so (``replaces``).
public struct SkillForm: Equatable, Sendable {
    public enum Step: Equatable, Sendable {
        case editing
        case saving
    }

    /// The part of the form a refusal is about: under it, it is said; nil, under the bar.
    public enum Field: Hashable, Sendable {
        case name, slug, description, content
    }

    /// What a save sends.
    public enum Write: Equatable, Sendable {
        case create(SkillMade)
        case change(SkillChange)
    }

    public let scope: SkillScope
    /// The skill's id; nil for one not made yet.
    public private(set) var id: String?
    public let may: SkillMay
    /// The skill as last read or saved; blank for a new one.
    public private(set) var base: SkillValues
    /// What it is called; a new skill's slug is made of it, so a refusal of either is let go as it changes.
    public var name: String {
        didSet {
            guard name != oldValue else { return }
            letGo(.name)
            letGo(.slug)
        }
    }

    public var description: String {
        didSet { if description != oldValue { letGo(.description) } }
    }

    public var autoAttach: Bool
    /// The Markdown as the editor last gave it (``typed(_:)``); the skill's own where the person has not touched it.
    public private(set) var content: String
    /// The person typed in the Markdown since it was last read or saved.
    public private(set) var touched = false
    public private(set) var step = Step.editing
    public private(set) var notice: SkillNotice?
    /// The server's words, or the form's, for a save that did not take, and the part they are about.
    public var refusal: (field: Field?, problem: FieldProblem)? {
        refused.map { (held: Refused) -> (field: Field?, problem: FieldProblem) in (field: held.field, problem: held.problem) }
    }

    /// What the last save made, said once: "Saved as version 5." where it made a new version, nothing where it changed no Markdown.
    public private(set) var told: String?

    private struct Refused: Equatable, Sendable {
        let field: Field?
        let problem: FieldProblem
    }

    private var refused: Refused?
    /// A save was refused for someone else's write, not read yet: the notice stands once it is.
    private var overtaken = false
    /// How many times the Markdown was touched: a save remembers the count it sent at, so words typed while it is on its way stay
    /// unsaved when it lands.
    private var edits = 0
    private var sent: Sent?

    private struct Sent: Equatable, Sendable {
        let edits: Int
    }

    /// The person, by id: a write of theirs from another device is told as theirs.
    public var me: String?
    /// The skill was deleted on the server while the form was open: nothing may be saved, the words stay to be copied.
    public private(set) var gone = false

    /// A new skill of `scope`.
    public init(new scope: SkillScope, may: SkillMay) {
        self.scope = scope
        self.may = may
        id = nil
        base = .blank
        name = ""
        description = ""
        autoAttach = false
        content = ""
    }

    /// Skill `skill` of `scope`, as read.
    public init(_ skill: Skill, scope: SkillScope, may: SkillMay) {
        self.scope = scope
        self.may = may
        id = skill.id
        let read = SkillValues(skill)
        base = read
        name = read.name
        description = read.description
        autoAttach = read.autoAttach
        content = read.content
    }

    // MARK: What is typed

    /// The person typed in the Markdown: marked once, its words read at a save.
    public mutating func touch() {
        edits += 1
        touched = true
        letGo(.content)
    }

    /// The words of an editor the person touched, given where the page reads them (on leaving the editor, at a save). Words that are
    /// the skill's own bytes leave nothing to save.
    public mutating func typed(_ words: String) {
        content = words
        if step == .editing, words.utf8.elementsEqual(base.content.utf8) { touched = false }
    }

    /// The editor's undo came back to a step: where its words are the skill's bytes as last read or saved, nothing is left to save.
    public mutating func returned(to words: String) {
        guard step == .editing, words.utf8.elementsEqual(base.content.utf8) else { return }
        content = words
        touched = false
    }

    /// The slug a new skill is made with, from its name; an open skill's own.
    public var slug: String {
        id == nil ? Self.slug(from: name) : base.slug
    }

    /// How many code points the Markdown holds, as the server counts its length.
    public var contentLength: Int {
        content.unicodeScalars.count
    }

    // MARK: What may be saved

    /// Why the form may not be saved yet, the part it is about: a name, a slug that can be made of it, the Markdown of a new skill,
    /// and Markdown within the server's length. Nil where it may.
    public var invalid: (field: Field, words: String)? {
        if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return (.name, SkillFormWords.nameNeeded) }
        if id == nil, slug.isEmpty { return (.slug, SkillFormWords.slugNeeded) }
        if id == nil || touched, content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return (.content, SkillFormWords.textNeeded) }
        if contentLength > Self.contentLimit { return (.content, SkillFormWords.tooLong(contentLength)) }
        return nil
    }

    /// Whether the person changed anything since it was read or saved; for a new skill, typed anything.
    public var changed: Bool {
        guard id != nil else { return !name.isEmpty || !description.isEmpty || !content.isEmpty || autoAttach }
        return touched || !change(over: base).isEmpty
    }

    /// Whether the check may be pressed: the person may write it, something changed, it is valid, and no save is on its way.
    public var saves: Bool {
        may.writes && !gone && step == .editing && changed && invalid == nil
    }

    /// Whether a save writes over someone else's change, which the person is asked first.
    public var replaces: Bool {
        notice != nil
    }

    /// A save asked: what it sends, or nil where none may be asked or nothing differs from the skill (its Markdown the same bytes).
    public mutating func save() -> Write? {
        guard saves else { return nil }
        refused = nil
        told = nil
        let values = current
        let write: Write
        if id == nil {
            let made = SkillMade(
                slug: slug, name: values.name, description: values.description.isEmpty ? nil : values.description, content: values.content,
                autoAttach: scope == .company ? values.autoAttach : nil
            )
            write = .create(made)
        } else {
            var change = change(over: base)
            guard !change.isEmpty else {
                touched = false
                return nil
            }
            change.basis = SkillBasis(version: base.version, updatedAt: base.updatedAt)
            write = .change(change)
        }
        step = .saving
        sent = Sent(edits: edits)
        return write
    }

    /// The form as typed, each part trimmed as it is sent (the Markdown as given).
    private var current: SkillValues {
        var values = base
        values.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        values.description = description.trimmingCharacters(in: .whitespacesAndNewlines)
        values.content = content
        values.autoAttach = autoAttach
        return values
    }

    /// What differs from `over`: only the parts changed, the Markdown only where touched and not its bytes.
    private func change(over: SkillValues) -> SkillChange {
        let now = current
        var change = SkillChange()
        if !now.name.utf8.elementsEqual(over.name.utf8) { change.name = now.name }
        if !now.description.utf8.elementsEqual(over.description.utf8) { change.description = now.description }
        if touched, !now.content.utf8.elementsEqual(over.content.utf8) { change.content = now.content }
        if may.everyChannel, now.autoAttach != over.autoAttach { change.autoAttach = now.autoAttach }
        return change
    }

    // MARK: What the server answered

    /// The save took: what it sent is the skill now, at the version answered; Markdown typed since it was sent stays changed. It says
    /// the version only where the save made one.
    public mutating func saved(_ skill: Skill) {
        let before = base.version
        let held = sent?.edits ?? edits
        let made = id == nil
        id = skill.id
        base = SkillValues(skill)
        (step, notice, sent, overtaken) = (.editing, nil, nil, false)
        touched = edits != held
        if !touched { content = base.content }
        told = SkillFormWords.saved(made: made, version: skill.version, before: before)
    }

    /// The save was refused in `error`: the person's words stay, the server's under the part it is about (a field it names; a slug
    /// taken for a new skill; an invalid request whose words name `content_md`, as the recorded refusal of its length does), else under
    /// the bar.
    public mutating func refused(_ error: SailError) {
        step = .editing
        sent = nil
        if let moved = error.moved {
            overtaken = true
            refused = Refused(field: nil, problem: FieldProblem(Self.words(by: moved.updatedByName, mine: me == moved.updatedBy)))
            return
        }
        let field = Self.field(of: error, made: id == nil)
        refused = Refused(field: field, problem: FieldProblem(SkillFormWords.refusal(error), of: error) { Self.field(named: $0) == field })
    }

    static func field(of error: SailError, made: Bool) -> Field? {
        guard case let .refused(refusal) = error else { return nil }
        if let named = refusal.fieldErrors.lazy.compactMap({ (field: FieldError) -> Field? in Self.field(named: field.field) }).first { return named }
        switch refusal.code {
        case .known(.conflict): return made ? .slug : nil
        case .known(.invalidRequest): return refusal.message.contains("content_md") ? .content : nil
        default: return nil
        }
    }

    private static func field(named key: String) -> Field? {
        switch key {
        case "name": .name
        case "slug": .slug
        case "description": .description
        case "content_md": .content
        default: nil
        }
    }

    /// The refusal said under `field`.
    public func refusal(on field: Field?) -> FieldProblem? {
        refused.flatMap { $0.field == field ? $0.problem : nil }
    }

    private mutating func letGo(_ field: Field) {
        if refused?.field == field { refused = nil }
        told = nil
    }

    // MARK: Someone else's write

    /// The skill as the server holds it now, told while the form is open (``SessionStore`` read it again on `foundations.changed`).
    /// One no newer than the form's is ignored (an earlier read landing late). Every part the person did not change takes it at once;
    /// where they changed a part it changed too, their words stay and the notice says who wrote. Nothing is told while a save is on its
    /// way: its answer says what the skill is.
    public mutating func heard(_ skill: Skill) {
        guard id == skill.id, step == .editing else { return }
        let theirs = SkillValues(skill)
        guard base.older(than: theirs) else { return }
        let was = base
        var clashes = false
        if Self.same(name, was.name) { name = theirs.name } else if Self.clash(name, was.name, theirs.name) { clashes = true }
        if Self.same(description, was.description) {
            description = theirs.description
        } else if Self.clash(description, was.description, theirs.description) {
            clashes = true
        }
        if autoAttach == was.autoAttach { autoAttach = theirs.autoAttach }
        if !touched { content = theirs.content } else if !Self.same(theirs.content, was.content) { clashes = true }
        base = theirs
        if clashes || overtaken || notice != nil { notice = notice(theirs) }
        if overtaken { (overtaken, refused) = (false, nil) }
    }

    private func notice(_ theirs: SkillValues) -> SkillNotice {
        let mine = me != nil && theirs.updatedBy == me
        return SkillNotice(who: theirs.updatedByName, theirs: theirs, mine: mine)
    }

    /// The person's own write of the skill from this device that the form did not send (a roll back from its history): it becomes the
    /// form's base, every part the person did not change takes it, and nothing is told, for it is no one else's.
    public mutating func rebased(_ skill: Skill) {
        guard id == skill.id, step == .editing else { return }
        let theirs = SkillValues(skill)
        guard base.older(than: theirs) else { return }
        if Self.same(name, base.name) { name = theirs.name }
        if Self.same(description, base.description) { description = theirs.description }
        if autoAttach == base.autoAttach { autoAttach = theirs.autoAttach }
        if !touched { content = theirs.content }
        base = theirs
    }

    /// A part changed from a sheet opened on `opened`: set where the person typed something else. Where the part moved meanwhile
    /// (someone else's write was taken while the sheet was up), the person's words are set and the notice says who wrote, so a save asks
    /// before it replaces theirs; nothing is overwritten unseen.
    public mutating func set(_ field: Field, to typed: String, openedOn opened: String) {
        guard !Self.same(typed, opened) else { return }
        let now = field == .name ? name : description
        if field == .name { name = typed } else if field == .description { description = typed }
        if !Self.same(now, opened) { notice = notice(base) }
    }

    /// The skill was deleted on the server while the form was open.
    public mutating func deleted() {
        guard id != nil, step == .editing else { return }
        gone = true
        notice = nil
    }

    private static func same(_ one: String, _ other: String) -> Bool {
        one.utf8.elementsEqual(other.utf8)
    }

    /// Whether the person's `mine`, changed from `was`, and `theirs` differ: both changed it, and not to the same words.
    private static func clash(_ mine: String, _ was: String, _ theirs: String) -> Bool {
        !same(theirs, was) && !same(mine, theirs)
    }

    /// The person let their changes go for the skill as it now is; never while a save of them is on its way.
    public mutating func useTheirs() {
        guard step == .editing else { return }
        name = base.name
        description = base.description
        autoAttach = base.autoAttach
        content = base.content
        touched = false
        notice = nil
        refused = nil
        overtaken = false
    }

    // MARK: Rules

    static func words(by who: String?, mine: Bool) -> String {
        mine ? SkillFormWords.changedElsewhere : SkillFormWords.changed(by: who)
    }

    /// The longest Markdown the server takes, in code points: said by the recorded refusal `refusal-skill-content-too-large`.
    public static let contentLimit = 32000

    /// The share of ``contentLimit`` past which the form says how much is used, before the limit is hit.
    public static let nearLimit = 0.9

    /// What the form says of the Markdown's length: how much of the limit, once past ``nearLimit``; nil before.
    public var lengthSaid: String? {
        let length = contentLength
        guard Double(length) >= Double(Self.contentLimit) * Self.nearLimit else { return nil }
        return SkillFormWords.length(length, of: Self.contentLimit)
    }

    /// The Markdown's own rule broken, said under it once the person changed something: past the server's length. Nothing while it
    /// only lacks words, which the form's check being off says.
    public var textSaid: String? {
        guard changed, let invalid, invalid.field == .content, contentLength > 0 else { return nil }
        return invalid.words
    }

    /// A slug made of `name`: its letters and digits lowercased, every other run of characters one hyphen, none at either end, as the
    /// recorded skills are named ("Release Checklist", `release-checklist`). Letters outside ASCII are folded to theirs where they have
    /// one, and left out where not.
    public static func slug(from name: String) -> String {
        let folded = name.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX")).lowercased()
        var slug = ""
        var gap = false
        for scalar in folded.unicodeScalars {
            if scalar.isASCII, CharacterSet.alphanumerics.contains(scalar) {
                if gap, !slug.isEmpty { slug.append("-") }
                slug.unicodeScalars.append(scalar)
                gap = false
            } else {
                gap = true
            }
        }
        return String(slug.prefix(Self.slugLength)).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
    }

    /// The most characters a slug made here holds.
    static let slugLength = 64
}

import Foundation

/// The sections of Home the person folded, kept on the device for each company (by its server's id), so Home comes back folded as
/// they left it, at the next launch too. The person's own choice alone: nothing the server says opens or folds a section.
struct HomeFolds: Equatable {
    private(set) var folded: Set<HomeFacts.Section> = []

    init(folded: Set<HomeFacts.Section> = []) {
        self.folded = folded
    }

    func holds(_ section: HomeFacts.Section) -> Bool {
        folded.contains(section)
    }

    mutating func toggle(_ section: HomeFacts.Section) {
        if folded.remove(section) == nil { folded.insert(section) }
    }

    static func key(company: String) -> String {
        "phone.home.folded\u{1F}" + company
    }

    /// The folds kept for `company`: none where nothing is kept; a section this version does not know is left out.
    static func read(company: String, from defaults: UserDefaults) -> Self {
        let names = defaults.stringArray(forKey: key(company: company)) ?? []
        return Self(folded: Set(names.compactMap(HomeFacts.Section.init(rawValue:))))
    }

    func write(company: String, to defaults: UserDefaults) {
        let names = HomeFacts.Section.allCases.filter(folded.contains).map(\.rawValue)
        if names.isEmpty { defaults.removeObject(forKey: Self.key(company: company)) } else { defaults.set(names, forKey: Self.key(company: company)) }
    }
}

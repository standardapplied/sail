import AppKit
import SailAPI
import SailControls
import SailLook

/// Add People, the kit's sheet with its filter and its list, at its real size: being read, listed, filtered with a person chosen,
/// adding, refused in the server's words, not known whether they were added, everyone here already, no one matching, a read that
/// failed, signed out, right to left.
@MainActor
extension GalleryEntry {
    static let addPeople = GalleryEntry(name: "add-people", title: "Add people", columns: 2, specimens: addPeopleSheets)

    static func addPeopleSheets(look: Look, mono: LabelFont) -> [Specimen] {
        guard let titleFont = try? TitleFont(directory: Gallery.fonts) else { return [] }
        let names = [("Bob Stone", "bob"), ("Carol Danvers", "carol"), ("Dan Abramowitz-Featherstonehaugh of the long name", "dan"), ("Erin", "erin"), ("Frank", "frank"), ("Grace Hopper", "grace"), ("دانة", "dana")]
        let people = AddPeopleFacts.People.read(names.enumerated().map { Candidate(id: "fde_\($0.offset)", name: $0.element.0, handle: $0.element.1) })
        func sheet(_ label: String, _ facts: AddPeopleFacts, rightToLeft: Bool = false) -> Specimen {
            let list = PeopleList(look: look, mono: mono, titleFont: titleFont)
            let sheet = Sheet.addPeople(list: list.listed, look: look, titleFont: titleFont, mono: mono)
            list.show(facts)
            sheet.show(facts)
            let content = sheet.laidOut()
            return Specimen(label: label, view: content, size: content.frame.size, rightToLeft: rightToLeft) { window in
                guard let field = sheet.field?.field, field.isEnabled else { return }
                window.makeFirstResponder(field)
            }
        }
        let refusal = "Channel members must not exceed 1000 active members."
        return [
            sheet("being read", AddPeopleFacts(people: .reading)),
            sheet("listed", AddPeopleFacts(people: people)),
            sheet("filtered, one chosen", AddPeopleFacts(people: people, filter: "ca", chosen: "fde_1")),
            sheet("adding", AddPeopleFacts(people: people, chosen: "fde_1", stage: .adding)),
            sheet("refused", AddPeopleFacts(people: people, chosen: "fde_1", stage: .refused(refusal))),
            sheet("not known whether they were added", AddPeopleFacts(people: people, chosen: "fde_1", stage: .unconfirmed)),
            sheet("refused after one not known", AddPeopleFacts(people: people, chosen: "fde_1", stage: .refused(refusal), unsure: true)),
            sheet("everyone is here", AddPeopleFacts(people: .read([]))),
            sheet("no one matches", AddPeopleFacts(people: people, filter: "zz")),
            sheet("their read failed", AddPeopleFacts(people: .failed("Sail could not reach the control plane: the network connection was lost.", again: Said.tryAgain))),
            sheet("signed out", AddPeopleFacts(people: people, closed: "Signed out")),
            sheet("a long refusal, cut", AddPeopleFacts(people: people, chosen: "fde_1", stage: .refused(longRefusal))),
            sheet("right to left, one chosen", AddPeopleFacts(people: people, chosen: "fde_6"), rightToLeft: true),
            sheet("right to left, refused", AddPeopleFacts(people: people, chosen: "fde_1", stage: .refused(refusal)), rightToLeft: true),
        ]
    }
}

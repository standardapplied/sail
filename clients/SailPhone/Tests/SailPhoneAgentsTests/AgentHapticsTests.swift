import SailPanels
import SailTouchLook
import Testing
@testable import SailPhoneAgents

/// What the agents' pages tell the kit's haptics and motion (DESIGN-SYSTEM.md section 3.7): an act is done as the server takes it,
/// refused as its words appear; a save is done with nothing left to save; and a line keeps its name as others come and go.
struct AgentHapticsTests {
    @Test func aRowsWriteIsDoneWhileItsRowStandsAndRefusedAsItsOwnWordsAppear() {
        let rows: Set<String> = ["deal", "ops"]
        let resting = WritesStanding(busy: [], refused: [], present: rows), sent = WritesStanding(busy: ["deal"], refused: [], present: rows)
        let refused = WritesStanding(busy: [], refused: ["deal"], present: rows)
        #expect(!WritesStanding.took(resting, sent) && !WritesStanding.refused(resting, sent))
        #expect(WritesStanding.took(sent, resting) && !WritesStanding.refused(sent, resting))
        #expect(!WritesStanding.took(sent, refused) && WritesStanding.refused(sent, refused))
        #expect(!WritesStanding.took(refused, resting), "a refusal let go is not an act done")
        #expect(!WritesStanding.took(sent, WritesStanding(busy: [], refused: [], present: ["ops"])), "its row left the list: nothing says the server took it")
        #expect(!WritesStanding.took(sent, WritesStanding(busy: [], refused: [], held: false)), "an agent's page that is gone says nothing of its write")
        let both = WritesStanding(busy: ["deal"], refused: ["ops"], present: rows)
        let bothRefused = WritesStanding(busy: [], refused: ["ops", "deal"], present: rows)
        #expect(WritesStanding.refused(both, bothRefused) && !WritesStanding.took(both, bothRefused), "refused while another row's refusal stands")
    }

    @Test func aSaveIsDoneWithNothingLeftToSaveAndRefusedWithSomething() {
        let saving = AgentSave(saving: true, unsaved: true)
        #expect(AgentSave.saved(saving, AgentSave(saving: false, unsaved: false)))
        #expect(!AgentSave.refused(saving, AgentSave(saving: false, unsaved: false)))
        #expect(AgentSave.refused(saving, AgentSave(saving: false, unsaved: true)))
        #expect(!AgentSave.saved(saving, AgentSave(saving: false, unsaved: true)))
        #expect(!AgentSave.saved(AgentSave(saving: false, unsaved: true), AgentSave(saving: false, unsaved: false)), "an edit undone is no save")
    }

    @Test func aLineKeepsItsNameAsOthersComeAndGoOverIt() {
        let before = NamedLine.named(["a", "b", "b"]) { $0 }.map(\.id)
        let after = NamedLine.named(["n", "a", "b", "b"]) { $0 }.map(\.id)
        #expect(Set(before).count == 3, "lines that say the same are told apart")
        #expect(Array(after.dropFirst()) == before)
    }
}

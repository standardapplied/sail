import SailPanels
import Testing
@testable import SailPhoneAgents

/// What the agents' pages tell the kit's haptics and motion (DESIGN-SYSTEM.md section 3.7): an act is done as the server takes it,
/// refused as its words appear; a save is done with nothing left to save; and a line keeps its name as others come and go.
struct AgentHapticsTests {
    @Test func aWriteIsDoneAsItIsTakenAndRefusedAsItsWordsAppear() {
        let resting = AgentWrites(busy: 0, refused: 0), sent = AgentWrites(busy: 1, refused: 0), refused = AgentWrites(busy: 0, refused: 1)
        #expect(!AgentWrites.took(resting, sent) && !AgentWrites.refused(resting, sent))
        #expect(AgentWrites.took(sent, resting) && !AgentWrites.refused(sent, resting))
        #expect(!AgentWrites.took(sent, refused) && AgentWrites.refused(sent, refused))
        #expect(!AgentWrites.took(refused, resting), "a refusal let go is not an act done")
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

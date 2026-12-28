@testable import SailPhoneKnowledge
import Testing

/// The knowledge editor's read: the file exactly as stored, so a save of it changes nothing the person did not touch.
@MainActor
@Suite struct KnowledgeEditScreenTests {
    @Test func theEditorReadsItsFileExactly() {
        #expect(KnowledgeEditScreen.reading("knw_a").request.path == "/v1/knowledge/knw_a?raw=true")
    }
}

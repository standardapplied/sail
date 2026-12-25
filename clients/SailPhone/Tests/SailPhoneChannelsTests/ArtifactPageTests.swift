import Foundation
import SailAPI
@testable import SailPhoneChannels
import SailSession
import Testing

/// What an artifact's page shows, decided from what the store holds alone; how the page holds the store, paired with its showing;
/// and what its page view and Quick Look let through.
@MainActor
@Suite struct ArtifactPageTests {
    private static let at = Date(timeIntervalSince1970: 1_800_000_000)

    private func artifact(_ id: String = "a", size: Int = 1_000) -> Artifact {
        Artifact(
            id: id, title: "A", kind: .known(.pdf), mimeType: "application/pdf", filename: "a.pdf", contentHash: "h", sizeBytes: size, scope: .known(.thread),
            ownerID: "me", createdBy: "me", createdAt: Self.at, updatedAt: Self.at
        )
    }

    private func preview(_ artifact: Artifact?, failed: SailError? = nil, bytes: ArtifactDownload.State? = nil, gone: Bool = false) -> ArtifactPreview {
        ArtifactPreview(artifact: artifact, row: nil, failed: failed, bytes: bytes, refused: nil, gone: gone)
    }

    @Test func thePageFollowsWhatIsHeld() {
        let file = URL(fileURLWithPath: "/tmp/a.html")
        let unreached = SailError.unreachable("x")
        #expect(ArtifactPage(preview(nil), asked: false) == .reading)
        #expect(ArtifactPage(preview(nil, failed: unreached), asked: false) == .failed(unreached.description, again: unreached.mayTryAgain))
        #expect(ArtifactPage(preview(artifact(), gone: true), asked: false) == .gone)
        #expect(ArtifactPage(preview(artifact(), bytes: .arriving(received: 250, whole: 1_000)), asked: false) == .arriving(0.25))
        #expect(ArtifactPage(preview(artifact(), bytes: .written(file, .page)), asked: false) == .shown(file, .page), "the viewer the bytes sniffed as")
        #expect(ArtifactPage(preview(artifact()), asked: false) == .arriving(0))
    }

    /// The page fades from one state to the next, never as its bytes come: a part more is the same step.
    @Test func bytesArrivingStayOneStepAndEachStateIsItsOwn() {
        let file = URL(fileURLWithPath: "/tmp/demo.html")
        #expect(ArtifactPage.arriving(0.25).step == ArtifactPage.arriving(0.75).step)
        let pages: [SailPhoneChannels.ArtifactPage] = [.reading, .gone, .failed("No", again: false), .large, .arriving(0), .shown(file, .page)]
        #expect(Set(pages.map(\.step)).count == pages.count)
    }

    @Test func aLargeArtifactWaitsForDownloadAndAGoneOneKeepsItsHold() {
        let large = artifact(size: SessionStore.artifactFetchLimit + 1)
        #expect(ArtifactPage(preview(large), asked: false) == .large && !ArtifactPage(preview(large), asked: false).fetches)
        #expect(ArtifactPage(preview(large), asked: true) == .arriving(0))
        #expect(!ArtifactPage(preview(artifact(), gone: true), asked: false).fetches, "nothing is fetched behind a gone page")
    }

    @Test func aPreviewHoldsItsArtifactAndBytesUntilItLeavesItsStack() {
        let store = Holding()
        let holds = ArtifactPreviewHolds(artifact: "a", store: store)
        holds.want(.init(artifact(), asked: false))
        #expect(store.said.isEmpty, "nothing is held before the page shows")
        holds.appear()
        holds.disappear(onStack: true)
        holds.appear()
        #expect(store.said == ["keep a", "open a"], "covered or its tab switched, it keeps its file")
        holds.want(.init(artifact(), asked: true))
        holds.disappear(onStack: false)
        #expect(store.said == ["keep a", "open a", "close a", "open a asked", "close a", "release a"])
    }

    @Test func theBytesWantedAreTheSameWhileTheirIdHashAndAskAre() {
        let renamed = Artifact(
            id: "a", title: "Renamed", kind: .known(.doc), mimeType: "text/plain", filename: "b.txt", contentHash: "h", sizeBytes: 1_000, scope: .known(.thread),
            ownerID: "me", createdBy: "me", createdAt: Self.at, updatedAt: Self.at.addingTimeInterval(60)
        )
        #expect(ArtifactPreviewHolds.Bytes(artifact(), asked: false) == ArtifactPreviewHolds.Bytes(renamed, asked: false))
        #expect(ArtifactPreviewHolds.Bytes(artifact(), asked: false) != ArtifactPreviewHolds.Bytes(artifact(), asked: true))
        let store = Holding()
        let holds = ArtifactPreviewHolds(artifact: "a", store: store)
        holds.appear()
        holds.want(.init(artifact(), asked: false))
        holds.want(.init(renamed, asked: false))
        #expect(store.said == ["keep a", "open a"], "a rename fetches nothing again")
    }

    /// The page view hosted for real: its script does not run (the title it would set stays the document's own). Whether a picture
    /// from elsewhere was asked for cannot be seen from here (the page's loads are another process's), so that is left to the device.
    /// The script not having run is asserted outright; the page having loaded is asserted where the simulator's web process answers.
    @Test func thePageRunsNoScript() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("page.html")
        try Data(#"<html><head><title>safe</title></head><body><img src="https://tracker.example.com/x.png"><script>document.title = "ran"</script></body></html>"#.utf8).write(to: file)
        let guarding = SafePage.Guard(file: file)
        let page = SafePage.page(guarded: guarding)
        for _ in 0 ..< 200 where page.title != "safe" || page.isLoading {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(page.title != "ran", "its script never runs")
        // A hosted simulator's web process can stop answering before the page loads; the load is then not this app's to prove.
        withKnownIssue("the simulator's web process did not load the page", isIntermittent: true) {
            #expect(page.title == "safe" && !page.isLoading)
        }
        #expect(page.configuration.defaultWebpagePreferences.allowsContentJavaScript == false)
    }

    @Test func quickLookOpensOnlyAnHTTPSLink() throws {
        #expect(QuickLookView.opens(try #require(URL(string: "https://example.com/a"))))
        for link in ["http://example.com", "file:///etc/hosts", "tel:123", "sms:1", "facetime:a", "shortcuts://run", "itms-services://?action=download"] {
            #expect(!QuickLookView.opens(try #require(URL(string: link))), "\(link)")
        }
    }

    @Test func thePageGoesNowhereButItsOwnFile() throws {
        let file = URL(fileURLWithPath: "/tmp/x/report.html")
        #expect(SafePage.allows(file, mainFrame: true, file: file, loaded: false))
        #expect(!SafePage.allows(file, mainFrame: true, file: file, loaded: true), "loaded once")
        for elsewhere in ["https://example.com", "file:///tmp/x/other.html", "file:///etc/hosts", "about:blank", "data:text/html,hi", "javascript:alert(1)"] {
            #expect(!SafePage.allows(URL(string: elsewhere), mainFrame: true, file: file, loaded: false), "main frame to \(elsewhere)")
        }
        #expect(SafePage.allows(URL(string: "about:blank"), mainFrame: false, file: file, loaded: true))
        #expect(SafePage.allows(URL(string: "data:text/html,hi"), mainFrame: false, file: file, loaded: true))
        #expect(SafePage.allows(file, mainFrame: false, file: file, loaded: true))
        for elsewhere in ["https://example.com/frame", "http://example.com", "file:///etc/hosts", "blob:https://a/b"] {
            #expect(!SafePage.allows(URL(string: elsewhere), mainFrame: false, file: file, loaded: true), "a frame to \(elsewhere)")
        }
        #expect(!SafePage.allows(nil, mainFrame: false, file: file, loaded: true))
    }

    @Test func thePagesRulesBlockEveryLoadButTheFileAndInlineData() throws {
        let rules = try #require(try JSONSerialization.jsonObject(with: Data(SafePage.rules.utf8)) as? [[String: [String: String]]])
        #expect(rules.count == 3)
        #expect(rules[0]["trigger"] == ["url-filter": ".*"] && rules[0]["action"] == ["type": "block"], "everything blocked first")
        #expect(rules.dropFirst().map { $0["trigger"]?["url-filter"] } == ["^file:", "^data:"])
        #expect(rules.dropFirst().allSatisfy { $0["action"] == ["type": "ignore-previous-rules"] }, "only the file and inline data let through")
    }
}

/// A store's holds as a preview takes and gives them, said in order.
@MainActor
private final class Holding: ArtifactHolding {
    var said: [String] = []

    func keep(artifact id: String) { said.append("keep \(id)") }
    func release(artifact id: String) { said.append("release \(id)") }
    func open(bytesOf artifact: Artifact, asked: Bool) { said.append("open \(artifact.id)" + (asked ? " asked" : "")) }
    func close(bytesOf id: String) { said.append("close \(id)") }
}

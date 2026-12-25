import Foundation
import SailAPI
@testable import SailPhoneChannels
import SailSession
import Testing

/// What an artifact's page shows, decided from what the store holds alone, and how its bytes are drawn.
@Suite struct ArtifactPageTests {
    private static let at = Date(timeIntervalSince1970: 1_800_000_000)

    private func artifact(_ kind: Artifact.Kind, mime: String = "application/octet-stream", size: Int = 1_000) -> Artifact {
        Artifact(
            id: "a", title: "A", kind: .known(kind), mimeType: mime, filename: "a", contentHash: "h", sizeBytes: size, scope: .known(.thread),
            ownerID: "me", createdBy: "me", createdAt: Self.at, updatedAt: Self.at
        )
    }

    private func preview(_ artifact: Artifact?, failed: SailError? = nil, bytes: ArtifactDownload.State? = nil) -> ArtifactPreview {
        ArtifactPreview(artifact: artifact, row: nil, failed: failed, bytes: bytes, refused: nil)
    }

    private let gone = SailError.refused(Refusal(code: .known(.notFound), message: "Artifact not found."))

    @Test func eachKindIsDrawnByWhatDrawsItBest() {
        #expect(ArtifactShow(artifact(.pdf)) == .quickLook && ArtifactShow(artifact(.image)) == .quickLook && ArtifactShow(artifact(.slides)) == .quickLook)
        #expect(ArtifactShow(artifact(.code)) == .text && ArtifactShow(artifact(.html)) == .page)
        #expect(ArtifactShow(artifact(.data, mime: "application/json")) == .text && ArtifactShow(artifact(.data, mime: "application/vnd.apache.parquet")) == .quickLook)
        #expect(ArtifactShow(artifact(.doc, mime: "text/markdown")) == .text && ArtifactShow(artifact(.sheet, mime: "text/csv")) == .text)
        #expect(ArtifactShow(artifact(.code, size: 2_000_000)) == .quickLook, "words too many to read go to Quick Look")
        #expect(ArtifactShow(artifact(.html, size: 6_000_000)) == .none, "a page too large to draw is offered to share")
    }

    @Test func thePageFollowsWhatIsHeld() {
        let file = URL(fileURLWithPath: "/tmp/a")
        #expect(ArtifactPage(preview(nil), asked: false) == .reading)
        let unreached = SailError.unreachable("x")
        #expect(ArtifactPage(preview(nil, failed: unreached), asked: false) == .failed(unreached.description, again: unreached.mayTryAgain))
        #expect(ArtifactPage(preview(nil, failed: gone), asked: false) == .gone)
        #expect(ArtifactPage(preview(artifact(.pdf), bytes: .failed(gone)), asked: false) == .gone)
        #expect(ArtifactPage(preview(artifact(.pdf), bytes: .arriving(received: 250, whole: 1_000)), asked: false) == .arriving(0.25))
        #expect(ArtifactPage(preview(artifact(.pdf), bytes: .written(file)), asked: false) == .shown(file, .quickLook))
        #expect(ArtifactPage(preview(artifact(.pdf)), asked: false) == .arriving(0))
    }

    @Test func aLargeArtifactWaitsForDownloadAndAGoneOneKeepsItsHold() {
        let large = artifact(.file, size: ArtifactShow.fetchLimit + 1)
        #expect(ArtifactPage(preview(large), asked: false) == .large && !ArtifactPage(preview(large), asked: false).fetches)
        #expect(ArtifactPage(preview(large), asked: true) == .arriving(0))
        #expect(ArtifactPage(preview(artifact(.pdf), bytes: .failed(gone)), asked: false).fetches, "a refusal as gone is not asked again by letting go")
    }
}

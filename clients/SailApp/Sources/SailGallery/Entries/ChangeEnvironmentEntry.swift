import AppKit
import SailAPI
import SailControls
import SailLook
import SailShell

/// V5's Change Environment sheet, drawn by the app's own sheet (``ChangeEnvironmentSheet``): as read, edited, its fields refused in
/// the server's words, in flight, refused because the Environment changed since it was read, refused otherwise, as Set Up for a
/// channel not set up, narrow, and right to left.
@MainActor
extension GalleryEntry {
    static let changeEnvironment = GalleryEntry(name: "change-environment", title: "Change Environment", columns: 2, specimens: changeEnvironments)

    static func changeEnvironments(look: Look, mono: LabelFont) -> [Specimen] {
        guard let titleFont = try? TitleFont(directory: Gallery.fonts) else { return [] }
        func sheet(_ label: String, _ model: ChangeEnvironment, width: Double = ChangeEnvironmentSheet.width, rightToLeft: Bool = false) -> Specimen? {
            let sheet = ChangeEnvironmentSheet(
                model, width: width, room: 2000, direction: rightToLeft ? .rightToLeft : .leftToRight, address: "", named: { _ in ("Grace", "14:20") }, look: look,
                titleFont: titleFont, mono: mono
            )
            guard let content = sheet.contentView else { return nil }
            return Specimen(label: label, view: content, size: content.frame.size, rightToLeft: rightToLeft) { _ in withExtendedLifetime(sheet) {} }
        }
        let read = ChannelEnvironment(
            channelID: EnvironmentSample.channel, setUp: true, repositories: EnvironmentSample.repositories, computer: EnvironmentSample.computer,
            agentsFound: ["claude-code"], changed: .init(by: EnvironmentSample.grace, at: EnvironmentSample.saved), tag: "read"
        )
        var added = ChangeEnvironment(read)
        added.fields.addRepo()
        added.fields.typeURL("github.com/acme/web", row: 3)
        added.fields.choose(.custom)
        var refused = added
        refused.fields.typePath("app", row: 3)
        refused.fields.typeCustom(.memory, "128")
        _ = refused.send()
        refused.refuse(.refused(Refusal(code: .known(.invalidRequest), message: "The request is invalid.", fieldErrors: [
            FieldError(field: "repositories[3].path", message: "Two repositories cannot share the folder app."), FieldError(field: "computer.memory", message: "Memory is at most 64 GB on this server."),
        ])), at: "")
        var saving = added
        _ = saving.send()
        var stale = added
        _ = stale.send()
        stale.outdated(by: ChannelEnvironment(
            channelID: read.channelID, setUp: true, repositories: read.repositories + [EnvironmentSample.web], computer: read.computer, agentsFound: read.agentsFound,
            changed: .init(by: EnvironmentSample.grace, at: EnvironmentSample.saved), tag: "theirs"
        ))
        var other = added
        _ = other.send()
        other.refuse(.refused(Refusal(code: .known(.forbidden), message: "Only people who may configure projects change a channel's Environment.")), at: "")
        var setUp = ChangeEnvironment(ChannelEnvironment(channelID: read.channelID, setUp: false, tag: "bare"))
        setUp.fields.typeURL("github.com/acme/app", row: 0)
        return [
            sheet("as read: each repository’s address and folder, the size", ChangeEnvironment(read)),
            sheet("edited: a repository added, Custom chosen", added),
            sheet("its fields refused in the server’s words", refused),
            sheet("saving: in flight, nothing in it acts", saving),
            sheet("refused: the Environment changed since it was read", stale),
            sheet("refused otherwise: the server’s words over the foot", other),
            sheet("Set up, for a channel not set up", setUp),
            sheet("narrow: each folder under its address", ChangeEnvironment(read), width: 440),
            sheet("right to left, changed since it was read", stale, rightToLeft: true),
        ].compactMap(\.self)
    }
}

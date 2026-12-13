import Foundation
import SailAPI
import SailKitTestSupport
import Testing

/// The Change Environment sheet's model: it starts from the Environment read, sends only what was edited over the tag it was read
/// with (both parts when it sets a channel up), keeps the edits when the Environment changed since and sends them over theirs, or
/// takes theirs on Start Over; and a refusal stands under the field it names, or over the foot.
@Suite struct ChangeEnvironmentTests {
    static let channel = "00000000-0000-7000-8000-000000000040"

    static func environment(computer: ChannelEnvironment.Computer? = .init(cpu: 4, memory: "8GB", disk: "50GB"), tag: String = "read") -> ChannelEnvironment {
        ChannelEnvironment(
            channelID: channel, setUp: true, repositories: [.init(url: "https://github.com/acme/app.git", path: "app"), .init(url: "https://github.com/acme/docs.git", path: "site")],
            computer: computer, agentsFound: ["claude-code"], tag: tag
        )
    }

    static func refusal(_ code: ErrorCode, _ message: String, fields: [(String, String)] = []) -> SailError {
        .refused(Refusal(code: .known(code), message: message, fieldErrors: fields.map { FieldError(field: $0.0, message: $0.1) }))
    }

    @Test func itStartsFromTheEnvironmentReadAndSendsNothingUnedited() throws {
        var sheet = ChangeEnvironment(Self.environment())
        #expect(sheet.fields.repos.map(\.url) == ["https://github.com/acme/app.git", "https://github.com/acme/docs.git"] && sheet.fields.repos.map(\.path) == ["app", "site"])
        #expect(sheet.fields.size == .medium && !sheet.setsUp && sheet.saves)
        #expect(sheet.change == EnvironmentChange())
        sheet.fields.typeURL("https://github.com/acme/docs-site.git", row: 1)
        #expect(sheet.fields.repos[1].path == "site", "a folder read follows no URL typed")
        let sending = sheet.send()
        let sent = try #require(sending)
        #expect(sent.tag == "read" && sent.change.computer == nil)
        #expect(sent.change.repositories == [.init(url: "https://github.com/acme/app.git", path: "app"), .init(url: "https://github.com/acme/docs-site.git", path: "site")])
        #expect(sheet.underWay && !sheet.saves && sheet.send() == nil)
    }

    @Test func aSizeNoPresetIsIsCustomAndOnlyAnEditedSizeIsSent() throws {
        let read = ChangeEnvironment(Self.environment(computer: .init(cpu: 6, memory: "12GB", disk: "80GB")))
        #expect(read.fields.size == .custom && read.fields.custom == [.cores: "6", .memory: "12", .disk: "80"] && read.change == EnvironmentChange())
        var unread = ChangeEnvironment(Self.environment(computer: .init(cpu: 4, memory: "8192MB", disk: "50GB")))
        #expect(unread.fields.size == .custom && unread.fields.custom[.memory] == "" && unread.change == EnvironmentChange(), "a size it cannot read is sent only when edited")
        unread.fields.choose(.large)
        #expect(unread.change == EnvironmentChange(computer: .init(cpu: 8, memory: "16GB", disk: "100GB")))
        var none = ChangeEnvironment(Self.environment(computer: nil))
        #expect(none.fields.size == .medium && none.change == EnvironmentChange())
        none.fields.choose(.small)
        #expect(none.change == EnvironmentChange(computer: .init(cpu: 2, memory: "4GB", disk: "30GB")))
    }

    /// Set Up starts from one empty repository and Medium, and sends both parts whatever is edited.
    @Test func setUpSendsBothParts() throws {
        let bare = ChannelEnvironment(channelID: Self.channel, setUp: false, tag: "bare")
        var sheet = ChangeEnvironment(bare)
        #expect(sheet.setsUp && sheet.fields.repos.count == 1 && sheet.fields.size == .medium)
        sheet.fields.typeURL("github.com/acme/app", row: 0)
        let sending = sheet.send()
        let sent = try #require(sending)
        #expect(sent.tag == "bare" && sent.change == EnvironmentChange(repositories: [.init(url: "https://github.com/acme/app", path: "app")], computer: .init(cpu: 4, memory: "8GB", disk: "50GB")))
        var empty = ChangeEnvironment(bare)
        #expect(empty.send()?.change == EnvironmentChange(repositories: [], computer: .init(cpu: 4, memory: "8GB", disk: "50GB")))
    }

    /// Changed since it was read: the edits stay, Save Changes sends them over theirs, and Start Over takes theirs.
    @Test func changedSinceItWasReadTheEditsStayForTheirTagOrStartOverTakesTheirs() throws {
        var sheet = ChangeEnvironment(Self.environment())
        sheet.fields.choose(.large)
        _ = sheet.send()
        var theirs = Self.environment(tag: "theirs")
        theirs = ChannelEnvironment(
            channelID: theirs.channelID, setUp: true, repositories: [.init(url: "https://github.com/acme/web.git", path: "web")], computer: theirs.computer, agentsFound: [],
            changed: .init(by: "fde_00000000000000000000000000000001", at: .distantPast), tag: "theirs"
        )
        sheet.outdated(by: theirs)
        #expect(sheet.theirs == theirs && !sheet.underWay && sheet.fields.size == .large && sheet.fields.refused.isEmpty)
        let sending = sheet.send()
        let again = try #require(sending)
        #expect(again.tag == "theirs" && again.change == EnvironmentChange(computer: .init(cpu: 8, memory: "16GB", disk: "100GB")))
        sheet.outdated(by: theirs)
        sheet.startOver()
        #expect(sheet == ChangeEnvironment(theirs) && sheet.fields.repos.map(\.path) == ["web"] && sheet.theirs == nil && sheet.tag == "theirs")
    }

    /// A refusal names the repositories sent, counting only those with a URL, and Custom's fields; one naming a size while a preset is
    /// chosen, or nothing of the sheet, stands over the foot; a failure to reach the server is said at its address.
    @Test func aRefusalStandsUnderTheFieldItNamesOrOverTheFoot() throws {
        var sheet = ChangeEnvironment(Self.environment())
        sheet.fields.addRepo()
        sheet.fields.addRepo()
        sheet.fields.typeURL("github.com/acme/web", row: 3)
        sheet.fields.choose(.custom)
        sheet.fields.typeCustom(.memory, "128")
        _ = sheet.send()
        sheet.refuse(Self.refusal(.invalidRequest, "The request is invalid.", fields: [
            ("repositories[2].url", "This is not a repository address."), ("repositories[1].path", "Two repositories cannot share the folder site."),
            ("computer.memory", "Memory is at most 64 GB on this server."),
        ]), at: "sail.example.com")
        #expect(sheet.fields.urlsRefused == [3: .init(said: "This is not a repository address.", remedy: nil)])
        #expect(sheet.fields.pathsRefused == [1: .init(said: "Two repositories cannot share the folder site.", remedy: nil)])
        #expect(sheet.fields.customRefused == [.memory: .init(said: "Memory is at most 64 GB on this server.", remedy: nil)] && sheet.fields.refused.isEmpty)
        sheet.fields.typeCustom(.memory, "64")
        sheet.fields.typePath("docs", row: 1)
        #expect(sheet.fields.customRefused.isEmpty && sheet.fields.pathsRefused.isEmpty && sheet.fields.urlsRefused.count == 1)
        sheet.fields.choose(.large)
        _ = sheet.send()
        sheet.refuse(Self.refusal(.invalidRequest, "Memory is at most 8 GB on this server.", fields: [("computer.memory", "Memory is at most 8 GB on this server.")]), at: "")
        #expect(sheet.fields.customRefused.isEmpty && sheet.fields.refused == ["Memory is at most 8 GB on this server."])
        _ = sheet.send()
        sheet.refuse(Self.refusal(.forbidden, "Only people who may configure projects change a channel's Environment."), at: "sail.example.com")
        #expect(sheet.fields.refused == ["Only people who may configure projects change a channel's Environment."])
        _ = sheet.send()
        sheet.refuse(.unreachable("lost"), at: "sail.example.com")
        #expect(sheet.fields.refused == ["Sail cannot reach the control plane at sail.example.com."] && !sheet.underWay)
    }

    /// A refusal naming a part not sent names no field of the sheet: it stands over the foot.
    @Test func aRefusalOfAPartNotSentStandsOverTheFoot() {
        var sheet = ChangeEnvironment(Self.environment())
        sheet.fields.choose(.large)
        _ = sheet.send()
        sheet.refuse(Self.refusal(.invalidRequest, "A folder has no spaces.", fields: [("repositories[0].path", "A folder has no spaces.")]), at: "")
        #expect(sheet.fields.pathsRefused.isEmpty && sheet.fields.refused == ["A folder has no spaces."])
    }

    /// The server's recorded refusal of two repositories cloned to one folder stands under both folders.
    @Test func theRecordedRefusalOfAFolderStandsUnderEachFolderItNames() throws {
        var sheet = ChangeEnvironment(Self.environment())
        sheet.fields.typePath("app", row: 1)
        _ = sheet.send()
        let exchange = try Exchange("refusal-environment-invalid", in: "wire")
        let said = "More than one repository is cloned to app: give each its own path."
        sheet.refuse(SailJSON.refusal(HTTPResponse(status: exchange.status, body: exchange.body), route: "PUT /v1/channels/{c}/environment"), at: "")
        #expect(sheet.fields.pathsRefused == [0: .init(said: said, remedy: nil), 1: .init(said: said, remedy: nil)] && sheet.fields.refused.isEmpty)
    }

    @Test func aPathWithNoURLSavesNothing() {
        var sheet = ChangeEnvironment(Self.environment())
        sheet.fields.addRepo()
        sheet.fields.typePath("orphan", row: 2)
        #expect(!sheet.saves && sheet.send() == nil)
    }

    /// New Project shares the rows: a refusal naming a repository's URL stands under it there too.
    @Test func newProjectSaysARefusedURLUnderIt() {
        var project = NewProject(agents: [])
        project.named("harbor")
        project.fields.typeURL("github.com/acme/app", row: 0)
        _ = project.send()
        project.refuse(Self.refusal(.invalidRequest, "The request is invalid.", fields: [("repos[0].url", "This is not a repository address.")]), at: "")
        #expect(project.fields.urlsRefused == [0: .init(said: "This is not a repository address.", remedy: nil)] && project.fields.refused.isEmpty)
    }
}

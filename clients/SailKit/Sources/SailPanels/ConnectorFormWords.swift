import Foundation
import SailAPI
import SailChat

/// The words of a connector's page, its forms, its sign-in, the catalog, an OAuth app's page, a machine's page and an enrolment, each
/// once: what the Mac will say, said alike.
public enum ConnectorWords {
    public static let companyConnector = "Company connector", yourConnector = "Your connector"
    public static let signInAgain = "Sign in again", signingIn = "Signing in"
    public static let whatAgentsMay = "What agents may do with it", signedInAs = "Signed in as"
    public static let test = "Test the connection", testing = "Testing"
    public static let edit = "Edit", delete = "Delete", deleting = "Deleting", save = "Save", saving = "Saving", more = "More"
    public static let withoutAsking = "Without asking", asksInInbox = "Asks in Inbox", never = "Never"
    /// The fail-closed default, said under the tools where some of a connector's tools are named by no policy.
    public static let othersAsk = "Tools not named here ask in the Inbox first."
    public static let keptOnServerSignIn = "Sail keeps its sign-in on the server. Agents never see it."
    public static let keptOnServerKey = "Sail keeps its key on the server. Agents never see it."
    public static let gone = "This connector is gone", goneSaid = "It was deleted on the server."
    public static let deleteAsk = "Delete this connector?", deleteSaid = "Agents lose what it gave them at once. Its sign-in or key is deleted on the server."
    public static let everyOtherTool = "Every other tool"
    /// HTTP API's two tools.
    public static let read = "Read", change = "Make changes"
    /// The form.
    public static let name = "Name", address = "Address", hosts = "Hosts it may reach", header = "Header", scheme = "Scheme"
    public static let key = "Key", keySet = "Set", keyNew = "Type a new key to replace it", keyPrompt = "Paste the key"
    public static let whose = "Whose", company = "Company", aChannel = "A channel", yours = "Yours", channel = "Channel", pickChannel = "Choose a channel"
    public static let hostsPrompt = "api.example.com", addressPrompt = "https://mcp.example.com"
    public static let newConnector = "New connector", addConnector = "Add a connector"
    public static let headerPrompt = "Authorization", schemePrompt = "Bearer", redirectPrompt = "https://sail.example.com"
    /// A new connector's form's primary, and a connector's state where nothing is wrong with it.
    public static let addIt = "Add connector", adding = "Adding", connected = "Connected"
    /// A plugin the catalog no longer holds.
    public static let notOffered = "Not offered any more", notOfferedSaid = "This server’s catalog no longer lists it."
    /// The catalog.
    public static let signsIn = "Sign in", withKey = "With a key", yourOwn = "Your own"
    public static let notSetUp = "Not set up"
    /// The OAuth app's page.
    public static let oauthApp = "OAuth app", clientID = "Client ID", clientSecret = "Client secret", redirect = "Server address"
    public static let secretSet = "Set", secretPrompt = "Paste the client secret", secretNew = "Type a new secret to replace it"
    public static let deleteApp = "Delete OAuth app", deleteAppAsk = "Delete this OAuth app?"
    public static let deleteAppSaid = "No one can sign in to new connectors of it until it is set again. Connectors signed in already keep working."
    public static let setUp = "Set it up", askAnAdmin = "Ask an admin to set it up."
    /// A machine's page and enrolment.
    public static let thisServer = "This server", cloudServer = "Cloud server", yourMac = "Your Mac", mac = "A Mac"
    public static let status = "Status", sandboxes = "Sandboxes", system = "System", lastSeen = "Last heard from", kind = "Kind"
    public static let revoke = "Revoke", revoking = "Revoking"
    public static let revokeSaid = "Sandboxes running on it are cut off at once, and its token stops working."
    public static let machineGone = "This machine is gone", machineGoneSaid = "It was revoked on the server."
    public static let enroll = "Enroll", enrolling = "Enrolling", enrollMachine = "Enroll a machine"
    public static let enrollCloudSaid = "Runs sandboxes for everyone."
    public static let enrollMacSaid = "Runs your own sandboxes, for you alone."
    public static let tokenShownOnce = "Copy the token now. Sail shows it once."
    public static let tokenIsCredential = "It is a credential: whoever holds it can run sandboxes as this machine until you revoke it."
    /// What the person does with the token, in WIRE.md 4o's own words (`sail runner connect --url <wss> --token <tok>`).
    public static let tokenUse = "On that machine, connect it with sail runner connect, giving it this address and this token."
    public static let tokenUseNoAddress = "On that machine, connect it with sail runner connect, giving it this token."
    public static let token = "Token", connectAddress = "Address", done = "Done"
    public static let command = "Command", commandShownOnce = "Copy the command now. Sail shows it once."
    public static let commandUse = "Run it on that machine to connect it."
    public static let enrolled = "Machine enrolled"
    /// Leaving the page that shows a machine's token before Done: it is shown once, so it is asked first.
    public static let tokenLeave = FormLeaving(
        title: "Leave without the token?", said: "Sail shows it once. Without it this machine cannot connect: revoke it and enroll it again.",
        leave: "Leave", stay: "Stay"
    )

    public static let changedElsewhere = "You changed this connector on another device."

    /// Someone else wrote the connector, as a skill's and an agent's say it: "ada changed this connector."; "Someone changed this
    /// connector." where the server names nobody; the person's own write (`mine`), as made on another device.
    public static func changedBy(_ who: String?, mine: Bool = false) -> String {
        if mine { return changedElsewhere }
        return (who.flatMap { $0.isEmpty ? nil : $0 } ?? "Someone") + " changed this connector."
    }

    public static let replaceAsk = "Replace their change?", replace = "Replace"
    public static let useTheirs = SkillFormWords.useTheirs, useTheirsNote = "Your changes to this connector go."
    public static let replaceSaid = "What you chose is saved over what they changed."
    public static let testFailed = "The test failed."
    public static let enterAddress = "Enter the address"

    /// A channel's connector: "# ops connector".
    public static func channelConnector(_ channel: String?) -> String {
        channel.map { "# \($0) connector" } ?? "Channel connector"
    }

    /// What `policy` lets an agent do, as a tool's row ends with it.
    public static func said(_ policy: ToolPolicy) -> String {
        switch policy {
        case .auto: withoutAsking
        case .askInbox: asksInInbox
        case .deny: never
        }
    }

    /// A test that worked: "It works. 3 tools found."; "It works." where none was counted.
    public static func worked(tools: Int) -> String {
        guard tools > 0 else { return "It works." }
        return tools == 1 ? "It works. 1 tool found." : "It works. \(tools.formatted()) tools found."
    }

    /// The server's words for a write that did not take; for one someone else's write got ahead of, who, or that it was the person's
    /// own (`me`).
    public static func refusal(_ error: SailError, to me: Myself = Myself()) -> String {
        if let moved = error.moved { return changedBy(moved.updatedByName ?? moved.updatedBy, mine: me.wrote(moved.updatedBy)) }
        return ChatWords.refusal(error) ?? error.description
    }

    /// Who may set up the OAuth app of a provider that is not set up: an admin, on its page; anyone else, by asking one.
    public static func notSetUp(_ provider: String) -> String {
        "\(provider) is not set up on this server yet."
    }

    /// A sign-in the person started: "Sign in to Google Workspace".
    public static func signIn(to name: String) -> String {
        "Sign in to \(name)"
    }

    /// A connector's form, edited: "Edit Company Stripe".
    public static func editing(_ name: String) -> String {
        "Edit \(name)"
    }

    /// A provider's OAuth app, as its page is called: "Google Workspace OAuth app".
    public static func oauthApp(of provider: String) -> String {
        "\(provider) OAuth app"
    }

    /// Enroll's title for a kind: "Enroll a cloud server", "Enroll a Mac".
    public static let enrollCloud = "A cloud server", enrollMac = "A Mac"

    /// What a provider's OAuth refusal (`sail://oauth/callback?error=…`, RFC 6749 4.1.2.1) means, in words: the sanitized code is never
    /// shown bare where it is one the standard names.
    public static func providerRefused(_ code: String) -> String {
        switch code {
        case "access_denied": "You did not allow access, so nothing was connected."
        case "invalid_scope": "The provider refused the access Sail asked for."
        case "unauthorized_client", "invalid_client": "The provider refused this server's OAuth app. Check its client ID and secret."
        case "server_error", "temporarily_unavailable": "The provider could not sign you in just now. Try again in a moment."
        default: "The provider refused the sign-in (\(code))."
        }
    }

    /// The sign-in's state ended (ten minutes on) before the provider sent the person back.
    public static let signInExpired = "The sign-in took too long and ended. Start it again."
    /// The system could not show the provider's page.
    public static let signInPageNotShown = "The sign-in page could not be opened."
    /// The provider's page could not be opened as the server gave it.
    public static let signInPageUnusable = "The server's sign-in page could not be opened."
    /// The provider sent the person back with no code and no refusal.
    public static let signInNoCode = "The provider sent no code back. Start the sign-in again."
}

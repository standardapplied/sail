import Foundation
import SailAPI
import SailWorkbench

/// A window's chats through their harness's own sign-in, which runs in a small terminal in the
/// workspace, in a sheet over the window: Sail holds no part of the sign-in, only the messages that
/// wait for it. One sheet at a time, for one workspace; every chat there that asks waits on it,
/// and once the sign-in's session ended with the workspace signed in, the sheet closes and each
/// message is sent. What each workspace says of its harness's sign-in (the word typed to sign in,
/// the sheet's line, the hosts its link is on, whether it holds one) is read from its agents, one
/// read at a time for all its chats; a harness that declares no word signs no one in here: no
/// sheet, the chat as it was.
@MainActor
public final class SignInFlow {
    /// A harness in a workspace, whose sign-in the workspace holds or not.
    public struct Workspace: Hashable, Sendable {
        public let place: Place
        public let harness: String

        public init(place: Place, harness: String) {
            self.place = place
            self.harness = harness
        }
    }

    public enum Stage: Equatable, Sendable {
        /// The sign-in runs; `link` is the first web address it printed, nil until then.
        case signingIn(link: URL?)
        /// The sign-in ended and the workspace holds none.
        case failed(link: URL?)
    }

    /// The sheet up: the workspace it signs in, its harness's name and what it says of its sign-in,
    /// how far the sign-in got, and which run of it this is, each Try Again the next.
    public struct Sheet: Equatable, Sendable {
        public let workspace: Workspace
        public let display: String
        public let signIn: ChatSignIn
        public internal(set) var stage: Stage
        public internal(set) var run: Int

        /// What Open Sign-In Page opens again; nil until the sign-in printed one.
        public var link: URL? {
            switch stage {
            case let .signingIn(link), let .failed(link): link
            }
        }
    }

    /// A message waiting for the sign-in: still in its draft, where its attachments are the
    /// box's, or logged under its chat's signed-out line already with those it carried.
    public struct Held: Equatable, Sendable {
        public let text: String
        public let attachments: [String]
        public let inDraft: Bool

        public init(text: String, attachments: [String], inDraft: Bool) {
            self.text = text
            self.attachments = attachments
            self.inDraft = inDraft
        }
    }

    private struct Known {
        let signIn: ChatSignIn?
        /// Nil where the workspace's read gave no answer for its harness.
        let signedIn: Bool?
        let at: ContinuousClock.Instant
    }

    /// How long a read that gave no answer stands before a message about to rest on it reads again.
    public static let unknownStands: Duration = .seconds(60)

    private struct Waiting {
        weak var conversation: ChatConversation?
        let held: [Held]
    }

    public private(set) var sheet: Sheet?
    private var known: [Workspace: Known] = [:]
    /// The read of each workspace under way, which every chat asking meanwhile waits for.
    private var reading: [Workspace: Task<Void, Never>] = [:]
    private var waiting: [Waiting] = []
    private var runs = 0
    private let client: @MainActor () -> SailClient?
    private let now: @MainActor () -> ContinuousClock.Instant
    /// The sheet opened, changed or closed.
    public var onChange: @MainActor () -> Void = {}

    public init(client: @escaping @MainActor () -> SailClient?, now: @escaping @MainActor () -> ContinuousClock.Instant = { .now }) {
        self.client = client
        self.now = now
    }

    /// The word typed in a chat to sign in to `workspace`'s harness, which is never sent; nil where
    /// a chat signs no one in there, or before it was read.
    public func word(of workspace: Workspace) -> String? {
        known[workspace]?.signIn?.word
    }

    /// Whether `workspace` said it holds no sign-in of its harness the last time it was read.
    public func signedOut(_ workspace: Workspace) -> Bool {
        known[workspace]?.signedIn == false
    }

    /// Whether `workspace` said it holds a sign-in of its harness the last time it was read.
    public func signedIn(_ workspace: Workspace) -> Bool {
        known[workspace]?.signedIn == true
    }

    /// What `workspace`'s agents say of its harness's sign-in now, read once for every chat that
    /// asks while the read is under way; a read that fails changes nothing known.
    public func read(_ workspace: Workspace) async {
        if let underWay = reading[workspace] { return await underWay.value }
        let read = Task { _ = await fetch(workspace) }
        reading[workspace] = read
        await read.value
        if reading[workspace] == read { reading[workspace] = nil }
    }

    /// `workspace` read again where a message is about to rest on it: never read, last read
    /// signed out, which a sign-in elsewhere may have mended since, or last read with no answer
    /// longer than ``unknownStands`` ago. Last read signed in, it is taken at its word, since a
    /// turn that finds it signed out says so, as it does for a message sent while no answer
    /// stands; and where its harness signs no one in here, nothing rests on it.
    func reread(_ workspace: Workspace) async {
        if let known = known[workspace] {
            guard known.signIn != nil, known.signedIn != true else { return }
            guard known.signedIn == false || now() - known.at >= Self.unknownStands else { return }
        }
        await read(workspace)
    }

    /// A turn in `workspace` came back signed out: so it is now, until it is read again.
    func foundSignedOut(_ workspace: Workspace) {
        guard let signIn = known[workspace]?.signIn else { return }
        known[workspace] = Known(signIn: signIn, signedIn: false, at: now())
    }

    /// What `workspace` says of its harness's sign-in now, kept as known; nil, and nothing known
    /// changed, where the read fails.
    private func fetch(_ workspace: Workspace) async -> Known? {
        guard case let .workspace(project, name) = workspace.place, let client = client(),
              let agents = try? await client.send(.agents(workspace: name, project: project, signIns: true)) else { return nil }
        let offer = agents.offered.first { $0.harness == workspace.harness }
        let read = Known(signIn: offer?.chat?.signIn, signedIn: offer?.signIn?.signedIn, at: now())
        known[workspace] = read
        return read
    }

    /// `conversation` asks for its workspace's sign-in, `held` waiting for it: the sheet opens for
    /// that workspace, or it waits on the one up for it. False, nothing asked, where its harness
    /// signs no one in, or while another workspace's sheet is up.
    @discardableResult
    func ask(_ conversation: ChatConversation, holding held: [Held]) -> Bool {
        let workspace = conversation.signInWorkspace
        guard let signIn = known[workspace]?.signIn, sheet.map({ $0.workspace == workspace }) ?? true else { return false }
        if sheet == nil {
            runs += 1
            sheet = Sheet(workspace: workspace, display: conversation.agent.display, signIn: signIn, stage: .signingIn(link: nil), run: runs)
        }
        waiting.removeAll { $0.conversation == nil || $0.conversation === conversation }
        waiting.append(Waiting(conversation: conversation, held: held))
        onChange()
        return true
    }

    /// `conversation` waits no more, its pane gone: the last to go closes the sheet, its sign-in no
    /// one's to finish.
    func leave(_ conversation: ChatConversation) {
        let before = waiting.count
        waiting.removeAll { $0.conversation == nil || $0.conversation === conversation }
        guard waiting.count < before, waiting.isEmpty, sheet != nil else { return }
        sheet = nil
        onChange()
    }

    /// The sheet's terminal printed more: while its run has no link yet, `addresses`, what the
    /// terminal finished printing, is read, and the first its harness's sign-in opens
    /// (``ChatSignIn/opens(_:)``) is the run's link, which it returns to open in the browser now,
    /// once. No other address it printed is ever opened.
    public func printed(_ addresses: () -> [String]) -> URL? {
        guard let sheet, case .signingIn(nil) = sheet.stage,
              let link = addresses().lazy.compactMap(sheet.signIn.opens).first else { return nil }
        self.sheet?.stage = .signingIn(link: link)
        onChange()
        return link
    }

    /// Run `run`'s session ended, for whatever reason, `succeeded` where its sign-in exited 0, and
    /// the workspace is read again: signed in, or no answer after a sign-in that succeeded, the
    /// sheet closes and each message held is sent, its turn then saying whether it was signed in;
    /// otherwise it failed, the harness's words staying in its terminal. Nothing for a run a Try
    /// Again or a cancel left, whether it ended then or while the workspace was read.
    public func ended(run: Int, succeeded: Bool) async {
        guard let asked = sheet, asked.run == run else { return }
        let signedIn = await fetch(asked.workspace)?.signedIn
        guard let sheet, sheet.run == asked.run else { return }
        guard signedIn == true || succeeded && signedIn == nil else {
            self.sheet?.stage = .failed(link: sheet.link)
            return onChange()
        }
        let went = waiting
        waiting = []
        self.sheet = nil
        onChange()
        for one in went {
            one.conversation?.signedIn(one.held)
        }
    }

    /// Try Again: the sign-in runs once more.
    public func retry() {
        guard case .failed? = sheet?.stage else { return }
        runs += 1
        sheet?.run = runs
        sheet?.stage = .signingIn(link: nil)
        onChange()
    }

    /// Cancel: the sheet closes, each message waiting where it was, in its draft or under its
    /// chat's signed-out line.
    public func cancel() {
        guard sheet != nil else { return }
        waiting = []
        sheet = nil
        onChange()
    }
}

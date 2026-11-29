import Foundation
import SailAPI
import SailWorkbench

/// A window's chats through their harness's own sign-in, which runs in a small terminal in the
/// workspace, in a sheet over the window: Sail holds no part of the sign-in, only the messages that
/// wait for it. One sheet at a time, for one workspace; every chat there that asks waits on it,
/// and once the sign-in's session ended with the workspace signed in, the sheet closes and each
/// message is sent. What each workspace says of its harness's sign-in (the word typed to sign in,
/// whether it holds one) is read from its agents; a harness that declares no word signs no one in
/// here: no sheet, the chat as it was.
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

    /// The sheet up: the workspace it signs in, its harness's name, how far the sign-in got, and
    /// which run of it this is, each Try Again the next.
    public struct Sheet: Equatable, Sendable {
        public let workspace: Workspace
        public let display: String
        public internal(set) var stage: Stage
        public internal(set) var run: Int

        /// What Open Sign-In Page opens again; nil until the sign-in printed one.
        public var link: URL? {
            switch stage {
            case let .signingIn(link), let .failed(link): link
            }
        }
    }

    /// A message waiting for the sign-in: still in its draft, or logged under its chat's
    /// signed-out line already.
    public struct Held: Equatable, Sendable {
        public let text: String
        public let inDraft: Bool

        public init(text: String, inDraft: Bool) {
            self.text = text
            self.inDraft = inDraft
        }
    }

    private struct Known {
        let word: String?
        let signedIn: Bool?
    }

    private struct Waiting {
        weak var conversation: ChatConversation?
        let held: Held?
    }

    public private(set) var sheet: Sheet?
    private var known: [Workspace: Known] = [:]
    private var waiting: [Waiting] = []
    private var runs = 0
    private let client: @MainActor () -> SailClient?
    /// The sheet opened, changed or closed.
    public var onChange: @MainActor () -> Void = {}

    public init(client: @escaping @MainActor () -> SailClient?) {
        self.client = client
    }

    /// The word typed in a chat to sign in to `workspace`'s harness, which is never sent; nil where
    /// a chat signs no one in there, or before it was read.
    public func word(of workspace: Workspace) -> String? {
        known[workspace]?.word
    }

    /// Whether `workspace` said it holds no sign-in of its harness the last time it was read.
    public func signedOut(_ workspace: Workspace) -> Bool {
        known[workspace]?.signedIn == false
    }

    /// What `workspace`'s agents say of its harness's sign-in now; a read that fails changes
    /// nothing known.
    public func read(_ workspace: Workspace) async {
        guard case let .workspace(project, name) = workspace.place, let client = client(),
              let agents = try? await client.send(.agents(workspace: name, project: project)) else { return }
        let offer = agents.offered.first { $0.harness == workspace.harness }
        known[workspace] = Known(word: offer?.chat?.signIn?.word, signedIn: offer?.signIn?.signedIn)
    }

    /// `conversation` asks for its workspace's sign-in, `held` waiting for it: the sheet opens for
    /// that workspace, or it waits on the one up for it. False, nothing asked, where its harness
    /// signs no one in, or while another workspace's sheet is up.
    @discardableResult
    func ask(_ conversation: ChatConversation, holding held: Held?) -> Bool {
        let workspace = conversation.signInWorkspace
        guard word(of: workspace) != nil, sheet.map({ $0.workspace == workspace }) ?? true else { return false }
        if sheet == nil {
            runs += 1
            sheet = Sheet(workspace: workspace, display: conversation.agent.display, stage: .signingIn(link: nil), run: runs)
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

    /// The sheet's terminal shows `link`: whether to open it in the browser now, only the first a
    /// run printed.
    public func printed(_ link: URL) -> Bool {
        guard case .signingIn(nil)? = sheet?.stage else { return false }
        sheet?.stage = .signingIn(link: link)
        onChange()
        return true
    }

    /// Run `run`'s session ended, for whatever reason, and the workspace is read again: signed in,
    /// the sheet closes and each message held is sent; otherwise, unknown included, it failed, the
    /// harness's words staying in its terminal. Nothing for a run a Try Again or a cancel left,
    /// whether it ended then or while the workspace was read.
    public func ended(run: Int) async {
        guard let asked = sheet, asked.run == run else { return }
        await read(asked.workspace)
        guard let sheet, sheet.run == asked.run else { return }
        guard known[sheet.workspace]?.signedIn == true else {
            self.sheet?.stage = .failed(link: sheet.link)
            return onChange()
        }
        let went = waiting
        waiting = []
        self.sheet = nil
        onChange()
        for one in went {
            if let held = one.held { one.conversation?.signedIn(held) }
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

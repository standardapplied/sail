import SailAPI
import SailPhoneShell
import SailTouchLook
import SwiftUI

/// The screens the app target hands the shell: the sign-in, Settings and Account are this target's; Home, Inbox, Terminals, a channel and what they open are what
/// the feature builders fill, by the ``Destinations`` they are handed, each given the live ``PhoneSession`` and the person.
public struct LiveScreens: PhoneScreens {
    /// What is shown where the person is, other than Settings and Account: one closure for each, called when the shell asks for the screen (so
    /// a closure is where a feature's screen is made, and it reads what it shows from the session's feed).
    public struct Destinations {
        public struct Context {
            public let session: PhoneSession
            public let me: Me
        }

        /// Home: the channels with their threads, the first tab.
        public var home: @MainActor (Context) -> AnyView
        public var inbox: @MainActor (Context) -> AnyView
        public var terminals: @MainActor (Context) -> AnyView
        /// A channel's destination: its threads. Given the channel as the person's row has it.
        public var channel: @MainActor (Channel, Context) -> AnyView
        /// A thread's destination, by its id.
        public var thread: @MainActor (String, Context) -> AnyView
        /// A sub-thread's, pushed over the thread it was spawned by, by its id.
        public var subthread: @MainActor (String, Context) -> AnyView
        /// One terminal session's, by its row's id.
        public var terminal: @MainActor (String, Context) -> AnyView
        /// A new thread, written in the channel named by its id, or in one the person picks first.
        public var newThread: @MainActor (String?, Context) -> AnyView
        /// Search across the person's channels, or in the one named by its id.
        public var search: @MainActor (String?, Context) -> AnyView
        /// Every thread at work across the person's channels, pushed over Home.
        public var working: @MainActor (Context) -> AnyView
        /// The person's unread threads across every channel; the threads they last opened.
        public var unread: @MainActor (Context) -> AnyView = { Self.placeholder(.unread, $0) }
        public var recent: @MainActor (Context) -> AnyView = { Self.placeholder(.recent, $0) }
        /// A thread's artifacts, by the thread's id, or with none every artifact the person may see; one artifact's preview, by its id.
        public var artifacts: @MainActor (String?, Context) -> AnyView = { Self.placeholder(.artifacts(thread: $0), $1) }
        public var artifact: @MainActor (String, Context) -> AnyView = { Self.placeholder(.artifact($0), $1) }
        /// A thread's sandbox, by the thread's id; its files, a folder of them by its path's key (nil, its sandbox's folder); one file,
        /// by its path's key.
        public var sandbox: @MainActor (String, Context) -> AnyView = { Self.placeholder(.sandbox(thread: $0), $1) }
        public var threadFiles: @MainActor (String, String?, Context) -> AnyView = { Self.placeholder(.threadFiles(thread: $0, folder: $1), $2) }
        public var threadFile: @MainActor (String, String, Context) -> AnyView = { Self.placeholder(.threadFile(thread: $0, path: $1), $2) }
        /// A thread's kept points; what changed in one file against a base (nil, the last commit).
        public var kept: @MainActor (String, Context) -> AnyView = { Self.placeholder(.kept(thread: $0), $1) }
        public var threadDiff: @MainActor (String, String, String?, Context) -> AnyView = { Self.placeholder(.threadDiff(thread: $0, path: $1, base: $2), $3) }
        /// The files of a thread's sandbox changed since one of its kept points, by the point's id.
        public var keptChanges: @MainActor (String, String, Context) -> AnyView = { Self.placeholder(.keptChanges(thread: $0, checkpoint: $1), $2) }
        /// Knowledge and the pages it opens.
        public var knowledge: @MainActor (KnowledgePlace, Context) -> AnyView = { Self.placeholder(.knowledge($0), $1) }
        /// The company's agents, from the drawer.
        public var agents: @MainActor (Context) -> AnyView
        /// One company agent's page, by its routine's id.
        public var agent: @MainActor (String, Context) -> AnyView
        /// A company agent's edit page, by its routine's id; a new agent's, nil.
        public var agentEdit: @MainActor (String?, Context) -> AnyView = { Self.placeholder(.agentEdit($0), $1) }
        /// Configure and the pages it opens.
        public var configure: @MainActor (ConfigurePlace, Context) -> AnyView = { Self.placeholder(.configure($0), $1) }
        /// A new agent's edit page, at home in the channel named by its id.
        public var newAgent: @MainActor (String, Context) -> AnyView = { Self.placeholder(.newAgent(channel: $0), $1) }
        /// A new workspace's form.
        public var newWorkspace: @MainActor (Context) -> AnyView = { Self.placeholder(.newWorkspace, $0) }
        /// What a channel is set up with, by the channel's id.
        public var channelSetup: @MainActor (String, Context) -> AnyView = { Self.placeholder(.channelSetup($0), $1) }
        /// A channel's Environment, by the channel's id.
        public var environment: @MainActor (String, Context) -> AnyView = { Self.placeholder(.environment($0), $1) }
        /// What stands under the side column's Channels head, the head included; nil, the shell's own bare channels.
        public var channels: @MainActor (PhoneShellModel, Context) -> AnyView?
        /// What a regular width shows beside a tab's list while none of its pages is open; nil, the shell's own line.
        public var empty: @MainActor (PhoneTab) -> AnyView?
        /// The drawer's Recents, told which of its threads are at work; nil, the shell's own, which marks none.
        public var recents: @MainActor (PhoneShellModel, Context) -> AnyView? = { _, _ in nil }

        public init(
            home: @escaping @MainActor (Context) -> AnyView = { Self.placeholder(.home, $0) },
            inbox: @escaping @MainActor (Context) -> AnyView = { Self.placeholder(.inbox, $0) },
            terminals: @escaping @MainActor (Context) -> AnyView = { Self.placeholder(.terminals, $0) },
            channel: @escaping @MainActor (Channel, Context) -> AnyView = { Self.placeholder(.channel($0.id), $1) },
            thread: @escaping @MainActor (String, Context) -> AnyView = { Self.placeholder(.thread($0), $1) },
            subthread: @escaping @MainActor (String, Context) -> AnyView = { Self.placeholder(.subthread($0), $1) },
            terminal: @escaping @MainActor (String, Context) -> AnyView = { Self.placeholder(.terminal($0), $1) },
            newThread: @escaping @MainActor (String?, Context) -> AnyView = { Self.placeholder(.newThread(channel: $0), $1) },
            search: @escaping @MainActor (String?, Context) -> AnyView = { Self.placeholder(.search(channel: $0), $1) },
            working: @escaping @MainActor (Context) -> AnyView = { Self.placeholder(.working, $0) },
            agents: @escaping @MainActor (Context) -> AnyView = { Self.placeholder(.agents, $0) },
            agent: @escaping @MainActor (String, Context) -> AnyView = { Self.placeholder(.agent($0), $1) },
            channels: @escaping @MainActor (PhoneShellModel, Context) -> AnyView? = { _, _ in nil },
            empty: @escaping @MainActor (PhoneTab) -> AnyView? = { _ in nil }
        ) {
            self.home = home
            self.inbox = inbox
            self.terminals = terminals
            self.channel = channel
            self.thread = thread
            self.subthread = subthread
            self.terminal = terminal
            self.newThread = newThread
            self.search = search
            self.working = working
            self.agents = agents
            self.agent = agent
            self.channels = channels
            self.empty = empty
        }

        /// What shows until a feature builder's screen does: the shell's own placeholder for the place.
        @MainActor
        public static func placeholder(_ destination: PhoneDestination, _ context: Context) -> AnyView {
            AnyView(PlaceholderScreens().screen(for: destination, me: context.me))
        }
    }

    private let app: PhoneApp
    private let destinations: Destinations

    public init(app: PhoneApp, destinations: Destinations = Destinations()) {
        self.app = app
        self.destinations = destinations
    }

    @ViewBuilder
    public func screen(for destination: PhoneDestination, me: Me) -> some View {
        switch destination {
        case .settings:
            SettingsScreen(app: app)
        case .account:
            AccountScreen(app: app)
        case .home, .inbox, .terminals, .channel, .thread, .subthread, .terminal, .newThread, .search, .working, .artifacts, .artifact, .agents, .agent, .configure,
             .environment, .sandbox, .threadFiles, .threadFile, .unread, .recent, .kept, .threadDiff, .keptChanges,
             .knowledge, .agentEdit, .newAgent, .channelSetup, .newWorkspace:
            if let session = app.session {
                let context = Destinations.Context(session: session, me: me)
                switch destination {
                case .home: destinations.home(context)
                case .inbox: destinations.inbox(context)
                case .terminals: destinations.terminals(context)
                case let .channel(id):
                    if let channel = me.channels.first(where: { $0.id == id }) { destinations.channel(channel, context) }
                case let .thread(id): destinations.thread(id, context)
                case let .subthread(id): destinations.subthread(id, context)
                case let .terminal(id): destinations.terminal(id, context)
                case let .newThread(channel): destinations.newThread(channel, context)
                case let .search(channel): destinations.search(channel, context)
                case .working: destinations.working(context)
                case .unread: destinations.unread(context)
                case .recent: destinations.recent(context)
                case let .artifacts(thread): destinations.artifacts(thread, context)
                case let .artifact(id): destinations.artifact(id, context)
                case .agents: destinations.agents(context)
                case let .agent(id): destinations.agent(id, context)
                case let .agentEdit(id): destinations.agentEdit(id, context)
                case let .configure(place): destinations.configure(place, context)
                case let .newAgent(channel): destinations.newAgent(channel, context)
                case .newWorkspace: destinations.newWorkspace(context)
                case let .channelSetup(channel): destinations.channelSetup(channel, context)
                case let .environment(channel): destinations.environment(channel, context)
                case let .sandbox(thread): destinations.sandbox(thread, context)
                case let .threadFiles(thread, folder): destinations.threadFiles(thread, folder, context)
                case let .threadFile(thread, path): destinations.threadFile(thread, path, context)
                case let .kept(thread): destinations.kept(thread, context)
                case let .threadDiff(thread, path, base): destinations.threadDiff(thread, path, base, context)
                case let .keptChanges(thread, checkpoint): destinations.keptChanges(thread, checkpoint, context)
                case let .knowledge(place): destinations.knowledge(place, context)
                case .settings, .account: EmptyView()
                }
            }
        }
    }

    @ViewBuilder
    public func channels(model: PhoneShellModel, me: Me) -> some View {
        if let session = app.session, let section = destinations.channels(model, Destinations.Context(session: session, me: me)) {
            section
        } else {
            BareChannels(model: model, me: me)
        }
    }

    @ViewBuilder
    public func recents(model: PhoneShellModel) -> some View {
        if let session = app.session, let me = model.me, let recents = destinations.recents(model, Destinations.Context(session: session, me: me)) {
            recents
        } else {
            DrawerRecents(model: model)
        }
    }

    @ViewBuilder
    public func empty(for tab: PhoneTab) -> some View {
        if let detail = destinations.empty(tab) { detail } else { NothingOpen() }
    }

    @ViewBuilder
    public func signIn(model _: PhoneShellModel) -> some View {
        Entry(app: app)
    }
}

/// What the shell shows while nobody is read: the welcome, or the launch's wait, each fading into the other (DESIGN-SYSTEM.md
/// section 3.7, launch). A sign-in a person just made that ends signed in is felt as done (``PhoneApp/signIns``); a session found
/// held as the welcome shows is not.
private struct Entry: View {
    let app: PhoneApp

    var body: some View {
        ZStack {
            switch app.phase {
            case .welcome: WelcomeScreen(model: app.welcome).arrives()
            case .launching, .signedIn: LaunchScreen(app: app).arrives()
            }
        }
        .fades(on: app.phase == .welcome)
        .haptic(.done, trigger: app.signIns) { old, new in new > old }
    }
}

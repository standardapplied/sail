import Foundation

/// A channel's Environment, as `GET /v1/channels/{c}/environment` answers it and `environment.changed` tells it: whether the
/// channel is set up, its repositories each with the folder it is cloned to, its workspaces' size (none when its definition names
/// none) and what became of a new size on the workspaces running, its template (none a moment after Set Up, until it is read), the
/// agents its definition installs that can chat, who changed it last and when, the tag a change sends to say what it changes, and,
/// in a read or a change's answer alone, what its reader may do and which of their own workspaces kept their old size. Every person
/// named is by their id, or `sail` for one that no longer resolves. A word of a vocabulary this app does not know is
/// kept as it came, and a field it does not know is not read.
public struct ChannelEnvironment: Codable, Equatable, Sendable {
    public struct Repository: Codable, Equatable, Sendable {
        public let url: String
        public let path: String

        public init(url: String, path: String) {
            self.url = url
            self.path = path
        }
    }

    /// Each workspace's size, cores and memory and disk as the server spells them ("8GB"); `pending` while a new size is being
    /// applied to the workspaces running; how many workspaces kept their old size (`keptOldSize`, told to everyone, never whose);
    /// and, in a read or a change's answer alone, which of the reader's own did (`failed`), each with the server's reason.
    public struct Computer: Codable, Equatable, Sendable {
        public struct Kept: Codable, Equatable, Sendable {
            public let workspace: String
            public let reason: String

            public init(workspace: String, reason: String) {
                self.workspace = workspace
                self.reason = reason
            }
        }

        public let cpu: Int
        public let memory: String
        public let disk: String
        public let pending: Bool?
        public let keptOldSize: Int?
        public let failed: [Kept]?

        public init(cpu: Int, memory: String, disk: String, pending: Bool? = nil, keptOldSize: Int? = nil, failed: [Kept]? = nil) {
            self.cpu = cpu
            self.memory = memory
            self.disk = disk
            self.pending = pending
            self.keptOldSize = keptOldSize
            self.failed = failed
        }

        /// The size as told, with the reader's own workspaces that kept their old size as `failed` says, while any workspace still
        /// kept its old size: told none did, none of theirs did either.
        func keeping(_ failed: [Kept]?) -> Self {
            Self(cpu: cpu, memory: memory, disk: disk, pending: pending, keptOldSize: keptOldSize, failed: keptCount > 0 ? failed : nil)
        }

        /// A new size is being applied to the workspaces running.
        public var applying: Bool {
            pending == true
        }

        /// The reader's own workspaces that kept their old size.
        public var kept: [Kept] {
            failed ?? []
        }

        /// How many workspaces kept their old size, the reader's own among them.
        public var keptCount: Int {
            keptOldSize ?? 0
        }

        /// The whole gigabytes a size the server spells ("8GB", "8 gb") names; nil for any other spelling.
        public static func gigabytes(_ spelled: String) -> Int? {
            let words = spelled.trimmingCharacters(in: .whitespaces)
            guard words.uppercased().hasSuffix("GB") else { return nil }
            return Int(words.dropLast(2).trimmingCharacters(in: .whitespaces))
        }

        private enum CodingKeys: String, CodingKey {
            case cpu, memory, disk, pending, failed
            case keptOldSize = "kept_old_size"
        }
    }

    /// What the reader may do to the Environment, as the server decides it: change it, set the channel up, and build and edit its
    /// template, which does not turn on the template's state (``ChannelEnvironment/templateOffers(me:)`` says what is offered now).
    public struct May: Codable, Equatable, Sendable {
        public let change: Bool
        public let setUp: Bool
        public let template: Bool

        public init(change: Bool, setUp: Bool, template: Bool = false) {
            self.change = change
            self.setUp = setUp
            self.template = template
        }

        private enum CodingKeys: String, CodingKey {
            case change, template
            case setUp = "set_up"
        }
    }

    /// The channel's template: its state, its version, whether a change of the repositories left it to be built again, who saved
    /// it last, when and with what note, its open edit, the last verb of an edit that did not succeed, and its build, running or
    /// ended.
    public struct Template: Codable, Equatable, Sendable {
        /// The open edit: its editor and since when they opened it or took it over, what the server is doing with it, when the
        /// server stopped the template for being left alone (`leftAt`, with `stopped` alone), and whom a take-over under way takes
        /// it from (`from`, with `takingOver` alone, `by` being already the one taking it).
        public struct Editing: Codable, Equatable, Sendable {
            public let by: String
            public let since: Date
            public let phase: Open<EditPhase>
            public let leftAt: Date?
            public let from: String?

            public init(by: String, since: Date, phase: Open<EditPhase> = .known(.open), leftAt: Date? = nil, from: String? = nil) {
                self.by = by
                self.since = since
                self.phase = phase
                self.leftAt = leftAt
                self.from = from
            }

            /// Whether it is open with nothing under way on it: the only time its editor saves it, discards it and opens its
            /// terminal, and another takes it over.
            public var rests: Bool {
                phase == .known(.open) || phase == .known(.stopped)
            }

            private enum CodingKeys: String, CodingKey {
                case by, since, phase, from
                case leftAt = "left_at"
            }
        }

        /// The last verb of an edit that did not succeed: which, who asked it and when, the same for every member; and, in a read
        /// or an answer alone and only for one who builds and edits the template, why in the server's words with what to do.
        public struct Failed: Codable, Equatable, Sendable {
            public let verb: Open<TemplateVerb>
            public let by: String
            public let at: Date
            public let reason: String?
            public let remedy: [RemedyPart]?

            public init(verb: Open<TemplateVerb>, by: String, at: Date, reason: String? = nil, remedy: [RemedyPart]? = nil) {
                self.verb = verb
                self.by = by
                self.at = at
                self.reason = reason
                self.remedy = remedy
            }

            /// Whether `other` is this failure: the same verb, asked by the same person at the same instant.
            public func isSame(as other: Failed?) -> Bool {
                verb == other?.verb && by == other?.by && at == other?.at
            }

            /// The failure as told, with what `held` says of it to its reader where `held` is this failure: an event never
            /// carries why.
            func keeping(_ held: Failed?) -> Self {
                guard let held, isSame(as: held) else { return self }
                return Self(verb: verb, by: by, at: at, reason: reason ?? held.reason, remedy: remedy ?? held.remedy)
            }
        }

        /// A build: who started it and when, the step it is on (from 1) of its steps by name, the groups a person waits through,
        /// and once it ended, when, and why it failed with what to do.
        public struct Build: Codable, Equatable, Sendable {
            /// A group of a build's steps, by the number (from 1) of the first step it holds: it runs to the step before the
            /// next group's.
            public struct Group: Codable, Equatable, Sendable {
                public let name: Open<BuildGroupName>
                public let firstStep: Int

                public init(name: Open<BuildGroupName>, firstStep: Int) {
                    self.name = name
                    self.firstStep = firstStep
                }

                private enum CodingKeys: String, CodingKey {
                    case name
                    case firstStep = "first_step"
                }
            }

            public let by: String
            public let startedAt: Date
            public let step: Int
            public let steps: Int
            public let stepNames: [String]
            public let groups: [Group]
            public let endedAt: Date?
            public let reason: String?
            public let remedy: [RemedyPart]?

            public init(
                by: String, startedAt: Date, step: Int, steps: Int, stepNames: [String], groups: [Group] = [], endedAt: Date? = nil, reason: String? = nil,
                remedy: [RemedyPart]? = nil
            ) {
                self.by = by
                self.startedAt = startedAt
                self.step = step
                self.steps = steps
                self.stepNames = stepNames
                self.groups = groups
                self.endedAt = endedAt
                self.reason = reason
                self.remedy = remedy
            }

            private enum CodingKeys: String, CodingKey {
                case by, step, steps, groups, reason, remedy
                case startedAt = "started_at"
                case stepNames = "step_names"
                case endedAt = "ended_at"
            }
        }

        public let state: Open<TemplateState>
        public let version: String?
        public let stale: Bool
        public let savedBy: String?
        public let savedAt: Date?
        public let note: String?
        public let editing: Editing?
        public let failed: Failed?
        public let build: Build?

        public init(
            state: Open<TemplateState>, version: String? = nil, stale: Bool = false, savedBy: String? = nil, savedAt: Date? = nil, note: String? = nil,
            editing: Editing? = nil, failed: Failed? = nil, build: Build? = nil
        ) {
            self.state = state
            self.version = version
            self.stale = stale
            self.savedBy = savedBy
            self.savedAt = savedAt
            self.note = note
            self.editing = editing
            self.failed = failed
            self.build = build
        }

        /// The template as told, with what `held` says to its reader of the failure it tells (``Failed/keeping(_:)``).
        func keeping(_ held: Template?) -> Self {
            Self(
                state: state, version: version, stale: stale, savedBy: savedBy, savedAt: savedAt, note: note, editing: editing,
                failed: failed.map { $0.keeping(held?.failed) }, build: build
            )
        }

        private enum CodingKeys: String, CodingKey {
            case state, version, stale, note, editing, failed, build
            case savedBy = "saved_by"
            case savedAt = "saved_at"
        }
    }

    /// Who last changed the definition, and when.
    public struct Changed: Codable, Equatable, Sendable {
        public let by: String
        public let at: Date

        public init(by: String, at: Date) {
            self.by = by
            self.at = at
        }
    }

    public let channelID: String
    public let setUp: Bool
    public let repositories: [Repository]
    public let computer: Computer?
    public let template: Template?
    public let agentsFound: [String]
    public let changed: Changed?
    public let tag: String
    /// What the reader may do; none in an event, which every member is told alike.
    public let may: May?

    public init(
        channelID: String, setUp: Bool, repositories: [Repository] = [], computer: Computer? = nil, template: Template? = nil, agentsFound: [String] = [],
        changed: Changed? = nil, tag: String, may: May? = nil
    ) {
        self.channelID = channelID
        self.setUp = setUp
        self.repositories = repositories
        self.computer = computer
        self.template = template
        self.agentsFound = agentsFound
        self.changed = changed
        self.tag = tag
        self.may = may
    }

    /// This Environment told by an event, which says nothing of its reader, with what `held`, read before, said of them: what they
    /// may do, which of their own workspaces kept their old size, and why the template's failed verb failed where it is the
    /// failure `held` holds.
    public func keeping(_ held: ChannelEnvironment?) -> Self {
        Self(
            channelID: channelID, setUp: setUp, repositories: repositories, computer: computer.map { $0.keeping(held?.computer?.failed) },
            template: template.map { $0.keeping(held?.template) }, agentsFound: agentsFound, changed: changed, tag: tag, may: held?.may
        )
    }

    private enum CodingKeys: String, CodingKey {
        case repositories, computer, template, changed, tag, may
        case channelID = "channel_id"
        case setUp = "set_up"
        case agentsFound = "agents_found"
    }
}

/// What a change of an Environment sends: the repositories, the size, or both; a part not sent is not changed, and one sent as it
/// is changes nothing. Sent to a channel not set up, it sets it up.
public struct EnvironmentChange: Encodable, Equatable, Sendable {
    public struct Size: Encodable, Equatable, Sendable {
        public let cpu: Int
        public let memory: String
        public let disk: String

        public init(cpu: Int, memory: String, disk: String) {
            self.cpu = cpu
            self.memory = memory
            self.disk = disk
        }
    }

    public let repositories: [ChannelEnvironment.Repository]?
    public let computer: Size?

    public init(repositories: [ChannelEnvironment.Repository]? = nil, computer: Size? = nil) {
        self.repositories = repositories
        self.computer = computer
    }
}

extension Endpoint where Response == ChannelEnvironment {
    /// Channel `id`'s Environment, read by every member.
    public static func environment(channel id: String) -> Self {
        Self(.get, Route.channel(id) + ["environment"])
    }

    /// Changes channel `id`'s Environment as `change` asks, over the one read with `tag`: refused as `precondition_failed` when it
    /// changed since. Answers the Environment, `201` when it set the channel up.
    public static func changeEnvironment(channel id: String, _ change: EnvironmentChange, tag: String) throws(SailError) -> Self {
        Self(.put, Route.channel(id) + ["environment"], headers: ["If-Match": tag], body: try SailJSON.encode(change))
    }
}

/// Where a project's template is: a version is current; one is being built; none is current and
/// the last build failed or was cut short; there has never been one; or the server has no container
/// engine to build one with.
public enum TemplateState: String, CaseIterable, Sendable {
    case ready, building, failed, missing, unavailable
}

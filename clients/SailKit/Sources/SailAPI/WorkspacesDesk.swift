import Foundation

/// Asking the control plane for what a Workspaces list shows, on any device: its projects, each
/// open project's workspaces, and how many of the person's sessions run in a workspace. It holds
/// the model a view draws and tells the view after each answer. An answer asked for someone signed
/// in before is dropped: `era` says which model asked, as request numbers start again in a new one.
@MainActor
public final class WorkspacesDesk {
    public var model: WorkspacesModel
    /// The API as the person signed in; nothing is asked without it.
    public var client: SailClient?
    public var era = 0
    /// When the projects were last asked for and not listed.
    public private(set) var triedAt: Date?
    /// The projects asked for last, ended once their answer, each open project's workspaces and
    /// the chosen one's sessions have landed: what a refresh and a test await.
    public private(set) var projectsAsked: Task<Void, Never>?
    /// Told after each change of the model.
    public var onChange: @MainActor () -> Void = {}
    /// The projects open, sorted, whenever a person or an answer changed which are.
    public var onExpanded: @MainActor ([String]) -> Void = { _ in }

    private let now: @MainActor () -> Date

    public init(model: WorkspacesModel, now: @escaping @MainActor () -> Date = { Date() }) {
        self.model = model
        self.now = now
    }

    /// The projects asked again, and each open project's workspaces after them: showing the list,
    /// a pull, Check Again and Try Again all ask both, so a template built meanwhile is seen.
    @discardableResult
    public func askProjects() -> Task<Void, Never> {
        let asked = model.askingProjects(), era = self.era
        onChange()
        let asking = Task {
            guard let client else { return }
            let answer = await Self.result { () async throws(SailError) in try await client.send(.projects) }
            guard era == self.era else { return }
            if case .failure = answer { triedAt = now() }
            let open = model.expanded
            var lists = [model.projectsListed(answer, request: asked).flatMap(list)]
            if model.expanded != open { onExpanded(model.expanded.sorted()) }
            lists += model.askExpanded().map(list)
            onChange()
            for listing in lists { await listing?.value }
        }
        projectsAsked = asking
        return asking
    }

    /// Lists the project request `request` asks for, the chosen one's rows counting their sessions:
    /// the listing ends once those are counted.
    @discardableResult
    public func list(_ request: Int) -> Task<Void, Never>? {
        guard let client, let name = model.project(of: request) else { return nil }
        let era = self.era
        return Task {
            let answer = await Self.result { () async throws(SailError) in try await client.send(.workspaces(project: name)) }
            guard era == self.era else { return }
            model.listed(answer, request: request, at: now())
            onChange()
            if case let .success(list) = answer, name == model.chosen { await countSessions(in: list, by: client)?.value }
        }
    }

    /// Asks each of the person's running workspaces in `list` for its sessions, so its row says
    /// how many of theirs run in it, drawn once all have answered; a workspace that cannot be asked
    /// says nothing of them. The route lists one workspace's sessions, so each is its own request.
    private func countSessions(in list: WorkspaceList, by client: SailClient) -> Task<Void, Never>? {
        let names = list.workspaces.filter { $0.owner == model.person.handle && $0.state == .known(.running) }.map(\.name)
        return count(names, in: list.project, by: client)
    }

    /// Asks `names` of `project` for their sessions, each request numbered, and tells once.
    @discardableResult
    private func count(_ names: [String], in project: String, by client: SailClient) -> Task<Void, Never>? {
        guard !names.isEmpty else { return nil }
        let era = self.era
        let asked = names.map { ($0, model.askingSessions(of: $0)) }
        return Task {
            var answers: [(String, Int, RunnerSessions)] = []
            for (name, request) in asked {
                if let listing = try? await client.send(.sessions(workspace: name, project: project)) { answers.append((name, request, listing)) }
            }
            guard era == self.era else { return }
            for (name, request, listing) in answers {
                model.sessionsListed(listing, project: project, workspace: name, request: request)
            }
            onChange()
        }
    }

    /// A session in workspace `name` of `project` started or went: its row counts again.
    public func recount(project: String, name: String) {
        guard let client, model.chosen == project else { return }
        count([name], in: project, by: client)
    }

    /// Opens a shut project or shuts an open one, its workspaces asked the first time; the projects
    /// open told, to be kept for the person.
    public func toggle(_ project: String) {
        if model.expanded.contains(project) {
            model.collapse(project)
        } else if let request = model.expand(project) {
            list(request)
        }
        onExpanded(model.expanded.sorted())
        onChange()
    }

    /// What `work` answers or how it failed, as the model takes both.
    public static func result<Value>(_ work: () async throws(SailError) -> Value) async -> Result<Value, SailError> {
        do throws(SailError) {
            return .success(try await work())
        } catch {
            return .failure(error)
        }
    }
}

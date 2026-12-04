import Foundation
import SailAPI

extension NewSession {
    /// The agents route's answer as New Session takes it: what can start, or why nothing was listed.
    public enum Answer: Equatable, Sendable {
        case agents(WorkspaceAgents)
        case failed(String, remedy: String?)

        /// `result` as New Session says it: a refusal in the server's sentence with its remedy's
        /// words, any other failure as it is said of the control plane at `controlPlane`.
        public init(_ result: Result<WorkspaceAgents, SailError>, at controlPlane: String) {
            switch result {
            case let .success(agents): self = .agents(agents)
            case let .failure(.refused(refusal)): self = .failed(refusal.message, remedy: NewSessionWords.remedy(refusal))
            case let .failure(error): self = .failed(error.said(at: controlPlane), remedy: nil)
            }
        }
    }

    /// What New Session shows: the route's harnesses and the Shell, or why no agent starts and
    /// whether the workspace still opens as a shell for the person.
    public enum Content: Equatable, Sendable {
        case offered(NewSession)
        case refused(sentence: String, remedy: String?, shell: Bool)

        public init(_ answer: Answer, memory: ModeMemory, preference: FormPreference = .terminal) {
            switch answer {
            case let .failed(sentence, remedy): self = .refused(sentence: sentence, remedy: remedy, shell: false)
            case let .agents(agents):
                guard let refusal = agents.refusal else {
                    self = .offered(NewSession(agents, memory: memory, preference: preference))
                    return
                }
                self = .refused(sentence: refusal.message, remedy: NewSessionWords.remedy(refusal), shell: refusal.code == .known(.notYourWorkspace))
            }
        }

        /// What is shown once `full`, the answer that read the workspace's sign-ins, lands after
        /// this opened on `quick`, which read none: the whole model replaced, since the workspace,
        /// its person, the refusals and the keys may all have changed between the two, the
        /// person's choices kept where they still stand, a refusal said in its place. Nil where
        /// this no longer shows `quick`: a key stored since or another press's answer is newer.
        public func reading(_ full: WorkspaceAgents, over quick: WorkspaceAgents, preference: FormPreference) -> Content? {
            guard case let .offered(panel) = self, panel.agents == quick else { return nil }
            return full.refusal == nil ? .offered(panel.reading(full)) : Content(.agents(full), memory: panel.memory, preference: preference)
        }
    }
}

extension ModeMemory {
    /// Where `person`'s starts are kept: one person on one control plane, so whoever signs in next
    /// on this device, or the same handle on another control plane, inherits nothing. The parts are
    /// joined by the unit separator, which neither an address nor a handle holds.
    public static func key(for person: WorkspacesModel.Person) -> String {
        ["sail.agentStarts", person.controlPlane, person.handle].joined(separator: "\u{1F}")
    }

    /// What `defaults` remember of `person`'s starts; nothing, before any or past a reading.
    public static func stored(in defaults: UserDefaults, for person: WorkspacesModel.Person) -> ModeMemory {
        defaults.data(forKey: key(for: person)).flatMap { try? JSONDecoder().decode(ModeMemory.self, from: $0) } ?? ModeMemory()
    }

    public func store(in defaults: UserDefaults, for person: WorkspacesModel.Person) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        defaults.set(data, forKey: Self.key(for: person))
    }
}

import SailAPI

extension SessionStore {
    /// The agents' list (`GET /v1/company/agents`) as a screen holds it: being read, read, or why it could not be.
    public enum AgentsRead: Equatable, Sendable {
        case reading
        case read(CompanyAgents)
        case failed(SailError)

        /// What was read; nil while it is read, or when it could not be.
        public var list: CompanyAgents? {
            if case let .read(list) = self { list } else { nil }
        }
    }

    /// A screen shows what the agents are doing (People and agents): the agents' list is read, once, and held until
    /// ``closeCompanyAgents()``; a read that failed is asked again. Only the read asked last is held. It is the server's answer at its
    /// `Seq`, held at no cursor; a screen that shows it reads it again each time it shows. Told `agents` changed, as a read of it is.
    /// Nothing unless it ``asks``.
    public func readCompanyAgents() {
        let failed = if case .failed? = companyAgents { true } else { false }
        guard asks, companyAgents == nil || failed else { return }
        companyAgents = .reading
        agentsAsked += 1
        let asked = agentsAsked
        onChange(.agents)
        spawn { [self] in
            let read: AgentsRead
            do throws(SailError) {
                read = .read(try await client.read(.companyAgents).response)
            } catch {
                guard !Task.isCancelled, !ends(error) else { return }
                read = .failed(error)
            }
            guard !Task.isCancelled, asked == agentsAsked, companyAgents != nil else { return }
            companyAgents = read
            onChange(.agents)
        }
    }

    /// No screen shows the agents' list any more: it is let go.
    public func closeCompanyAgents() {
        companyAgents = nil
    }
}

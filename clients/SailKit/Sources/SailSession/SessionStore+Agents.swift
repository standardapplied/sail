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
    /// `Seq`, held at no cursor; a screen that shows it reads it again each time it shows, and while it shows, the stream's word that
    /// the agents or the company's routines changed reads it again (``agentsChanged()``). Told `agents` changed, as a read of it is.
    /// Nothing unless it ``asks``.
    public func readCompanyAgents() {
        agentHolders.insert(Self.sheetHolder)
        read()
    }

    /// People and agents no longer shows the agents' list: it is let go unless a thread screen watches it still
    /// (``watchCompanyAgents()``), and a read of it on its way is then not held.
    public func closeCompanyAgents() {
        agentHolders.remove(Self.sheetHolder)
        letGoUnheld()
    }

    /// A thread screen needs what the agents' list says of the person (a note's Sign in is offered only while they are signed out):
    /// it is read as ``readCompanyAgents()`` reads it and held until every holder let go of it, the token this returns ending this
    /// screen's hold (``unwatchCompanyAgents(_:)``). Nothing is read twice for two holders.
    public func watchCompanyAgents() -> Int {
        agentWatches += 1
        agentHolders.insert(agentWatches)
        read()
        return agentWatches
    }

    /// The thread screen that watched with `token` lets go: the list goes once nothing else holds it.
    public func unwatchCompanyAgents(_ token: Int) {
        agentHolders.remove(token)
        letGoUnheld()
    }

    /// People and agents' hold, apart from every thread screen's.
    private static let sheetHolder = 0

    private func read() {
        let failed = if case .failed? = companyAgents { true } else { false }
        guard asks, companyAgents == nil || failed else { return }
        companyAgents = .reading
        onChange(.agents)
        if agentsReading { agentsStale = true } else { readAgents() }
    }

    private func letGoUnheld() {
        guard agentHolders.isEmpty else { return }
        companyAgents = nil
        agentsAsked += 1
        (agentsReading, agentsStale) = (false, false)
        refreshed(sent: .max)
    }

    /// The stream said the agents or the company's routines (a company agent's run among them) changed: the list a screen shows is
    /// read again, shown as it is meanwhile, no sooner than ``agentsFloor`` after the last read went, whoever holds it. One read at a
    /// time: what is heard while one is on its way asks one more after it, and what is heard while one waits out the floor it reads
    /// itself; so a burst of events is two reads at most, never one an event.
    func agentsChanged() {
        guard asks, companyAgents != nil else { return }
        again(floored: true)
    }

    /// What the list says changed for the person themselves (`agent_auth.changed`: they just signed in to a harness, or out), or a write
    /// of theirs was answered: read again at once, whoever holds it, never waiting out the floor; a read that waits out the floor is
    /// overtaken by this one, and one on its way asks one more after it, at once too. These are rare and personal, and a sheet waits on
    /// them.
    func agentsChangedNow() {
        guard asks, companyAgents != nil else { return }
        if agentsReading, !agentsWaiting {
            (agentsStale, agentsStaleNow) = (true, true)
        } else {
            readAgents(floored: false)
        }
    }

    /// Whoever holds the list asks it read again now (Try again, a pull, the stream back after a break): read through the holds there
    /// are, never adding one, no sooner than the floor; a failure shown is read as if first. A read already on its way or waiting is
    /// that read: asked twice, it reads once.
    func readHeldAgents() {
        guard asks, !agentHolders.isEmpty else { return }
        if companyAgents == nil || companyAgents?.list == nil {
            companyAgents = .reading
            onChange(.agents)
        }
        if !agentsReading { readAgents(floored: true) }
    }

    /// A read again: one more after the one on its way, none beside one that waits out the floor (it goes later and reads what is heard
    /// now), else one now.
    private func again(floored: Bool) {
        if agentsReading {
            if !agentsWaiting { agentsStale = true }
        } else {
            readAgents(floored: floored)
        }
    }

    /// The agents' list read; its answer held while a screen still shows it, a failure only where nothing was read before, which a
    /// read again that fails keeps shown. A read again (`floored`) goes no sooner than ``agentsFloor`` after the last went: a company of
    /// hundreds of agents, each run of which says the routines changed, costs a read every two seconds at most; the first read, or one
    /// after a failure shown, goes at once. Each read that goes is counted (``AgentsPageHold/agentsSent``): what it lands with is true
    /// of everything answered before it went.
    private func readAgents(floored: Bool = false) {
        agentsAsked += 1
        let asked = agentsAsked
        (agentsReading, agentsStale, agentsStaleNow) = (true, false, false)
        spawn { [self] in
            let wait = floored ? (agentsPage.agentsSentAt.map { $0 + Self.agentsFloor } ?? .zero) - uptime() : .zero
            if wait > .zero {
                agentsPage.waitingFor = asked
                let slept = (try? await sleep(wait)) != nil
                if agentsPage.waitingFor == asked { agentsPage.waitingFor = nil }
                guard slept else { return }
            }
            guard !Task.isCancelled, asked == agentsAsked else { return }
            agentsPage.agentsSentAt = uptime()
            agentsPage.agentsSent += 1
            let sent = agentsPage.agentsSent
            let read: AgentsRead?
            do throws(SailError) {
                read = .read(try await client.read(.companyAgents).response)
            } catch {
                read = Task.isCancelled || ends(error) ? nil : .failed(error)
            }
            guard !Task.isCancelled, asked == agentsAsked else { return }
            agentsReading = false
            settleAgentWrites(sent: sent)
            if let read, let held = companyAgents, read.list != nil || held.list == nil {
                companyAgents = read
                forgetStaleRefusals()
                onChange(.agents)
            }
            refreshed(sent: sent)
            if agentsStale { readAgents(floored: !agentsStaleNow) }
        }
    }
}

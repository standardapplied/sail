extension SessionStore {
    /// The number an app's icon shows, and the rail's Inbox: what needs the person, as the server counts it (`me.inbox_needs_you`,
    /// which the server's own pushes carry as the badge too); none while no one is read. The one place the number comes from, so what
    /// the server adds to it (a terminal that wants the person) reaches every icon at once.
    public var appBadge: Int {
        max(0, me?.inboxNeedsYou ?? 0)
    }
}

extension SessionStore {
    /// The number an app's icon shows: the server's one count (`me.badge_count`, what needs the person in the inbox plus terminals that
    /// ask, which its own pushes carry as the badge too); none while no one is read. A read without it falls back to `inbox_needs_you`:
    /// a new server leaves it out only at zero, where the inbox is zero too, and an older server never sends it.
    public var appBadge: Int {
        max(0, me?.badgeCount ?? me?.inboxNeedsYou ?? 0)
    }
}

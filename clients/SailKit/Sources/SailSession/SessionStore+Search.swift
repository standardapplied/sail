import SailAPI

extension SessionStore {
    /// Who a search page asks the server as, while the store asks it at all (``asks``); nil once it stops, is signed out or speaks
    /// a newer wire. A search is a snapshot its page holds (``SailPanels/SearchModel``), not a list the store keeps true, so the
    /// store holds none of it.
    public var searcher: SailClient? {
        asks ? client : nil
    }
}

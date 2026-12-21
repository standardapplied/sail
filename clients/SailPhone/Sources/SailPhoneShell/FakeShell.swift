import SailAPI

/// The shell filled from memory, for a screenshot or a test: no server is asked. Names and numbers are made up and say so.
public enum FakeShell {
    public static let me = Me(
        person: Me.Person(id: "p-maya", name: "Maya Okafor"),
        server: Me.Server(id: "s-harbor", name: "Harbor Works"),
        channels: [
            Channel(id: "c-sail", name: "sail", agentsPaused: false, unread: true, needsYou: true),
            Channel(id: "c-infra", name: "infra", agentsPaused: false, unread: true),
            Channel(id: "c-design", name: "design", agentsPaused: false, unread: false),
            Channel(id: "c-release", name: "release-notes", agentsPaused: false, unread: false),
            Channel(id: "c-support", name: "support-triage-with-a-very-long-name-indeed", agentsPaused: false, unread: false),
            Channel(id: "c-lab", name: "lab", agentsPaused: true, unread: false),
        ],
        inboxOpen: 7, inboxNeedsYou: 2
    )
}

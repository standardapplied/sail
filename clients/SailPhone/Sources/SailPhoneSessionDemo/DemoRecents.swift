import SailPhoneShell

/// The places the demo's person last opened (`-fake-recents`), newest first, for the drawer's Recent to show: threads and a terminal
/// of the recorded wire.
public enum DemoRecents {
    public static let places = [
        Recent(kind: .thread, place: DemoThreads.Known.designSpec, title: "Update the design spec", subtitle: "# design"),
        Recent(kind: .terminal, place: "00000000-0000-7000-8000-000000000046/app-claude", title: "API server", subtitle: "Terminal · Fix the flaky upload test"),
        Recent(kind: .thread, place: DemoThreads.Known.release, title: "Release 0.84.18", subtitle: "# app"),
        Recent(kind: .thread, place: DemoThreads.Known.shipHeader, title: "Ship terminal header", subtitle: "# app"),
    ]

    /// More than the drawer shows before Show more (`-fake-recents-many`).
    public static let many = places + [
        Recent(kind: .thread, place: DemoThreads.id(731), title: "Disk alerts on node 4", subtitle: "# infra"),
        Recent(kind: .thread, place: DemoThreads.Known.chiefOfStaff, title: "Chief of Staff", subtitle: "# app"),
        Recent(kind: .thread, place: DemoThreads.Known.launchChecklist, title: "Launch checklist", subtitle: "# app"),
        Recent(kind: .thread, place: DemoThreads.Known.signedOut, title: "Flaky resize test", subtitle: "# app"),
    ]

    /// Two places (`-fake-recents-few`).
    public static let few = Array(places.prefix(2))
}

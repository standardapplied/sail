import SailPhoneShell

/// The places the demo's person last opened (`-fake-recents`), newest first, for the drawer's Recent to show: threads and a terminal
/// of the recorded wire.
enum DemoRecents {
    @MainActor
    static func seed(_ shell: PhoneShellModel) {
        let places = [
            Recent(kind: .thread, place: DemoThreads.Known.designSpec, title: "Update the design spec", subtitle: "# design"),
            Recent(kind: .terminal, place: "00000000-0000-7000-8000-000000000046/app-claude", title: "API server", subtitle: "Terminal · Fix the flaky upload test"),
            Recent(kind: .thread, place: DemoThreads.Known.release, title: "Release 0.84.18", subtitle: "# app"),
            Recent(kind: .thread, place: DemoThreads.Known.shipHeader, title: "Ship terminal header", subtitle: "# app"),
        ]
        for place in places.reversed() { shell.remember(place) }
    }
}

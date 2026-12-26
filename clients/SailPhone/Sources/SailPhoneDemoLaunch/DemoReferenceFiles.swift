import SailPanels

/// The files a thread's `@` list offers in the demo (`-refs-files`), plainly a demo's: a few paths of a small project, two changed in
/// the thread's work; or its computer stopped, or being started; or none, as a person who is not the thread's owner is offered.
enum DemoReferenceFiles {
    static func offer(_ name: String?) -> ReferenceFiles {
        switch name {
        case "stopped": .stopped(starting: false)
        case "starting": .stopped(starting: true)
        case "none": .absent
        default:
            .found([
                ReferenceFile(path: "docs/release/README.md", changed: true), ReferenceFile(path: "docs/release/notes-draft.md", changed: true),
                ReferenceFile(path: "reports/q1/revenue-model.csv"), ReferenceFile(path: "src/Retry.swift"),
            ])
        }
    }
}

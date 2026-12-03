import Foundation

/// The projects a person left open in a Workspaces list, kept in a device's defaults for each
/// person at each control plane: a launch shows the list as they left it.
public struct OpenProjects {
    public static let kind = "sail.expanded"

    private let defaults: UserDefaults

    public init(_ defaults: UserDefaults) {
        self.defaults = defaults
    }

    public func last(of person: WorkspacesModel.Person) -> [String] {
        defaults.stringArray(forKey: person.key(Self.kind)) ?? []
    }

    public func keep(_ names: [String], of person: WorkspacesModel.Person) {
        defaults.set(names, forKey: person.key(Self.kind))
    }
}

public extension WorkspacesModel.Person {
    /// The key a device's defaults keep `kind` under for this person at this control plane.
    func key(_ kind: String) -> String {
        [kind, controlPlane, handle].joined(separator: "\u{1F}")
    }
}

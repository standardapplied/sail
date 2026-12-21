import SailPhoneSession
import SailPhoneTerminals

/// What the launch arguments make of the Terminals' demo: its script for the demo server, and its scripted shells.
public enum TerminalsDemo {
    /// The scripts the demo server plays for the Terminals.
    public static func scripts(arguments: [String] = CommandLine.arguments) -> [any DemoScript] {
        [TerminalsScript(arguments: arguments)]
    }
}

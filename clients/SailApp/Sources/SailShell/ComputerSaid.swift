import AppKit
import SailAPI
import SailControls
import SailLook
import SailSession

/// What a thread's Terminal or Files say in their place of its computer, to its owner alone (WIRE.md section 4i), as the one
/// ``EmptyState`` with its one primary button: none yet, with Start Computer; being made or started, Start Computer busy; stopped,
/// in Files and in a Terminal made before it stopped, with Start Computer (a Terminal a person opens starts it); and failed, why,
/// with Try Again. A start of it refused says the server's words in place of the body, and one whose answer never came says it is
/// not known; either button asks again, and one under way is busy.
package enum ComputerSaid: Equatable {
    case none(start: CommandOutcome?)
    case starting
    case stopped(start: CommandOutcome?)
    case failed(reason: String?, start: CommandOutcome?)

    /// It said in `part`'s place in `look`, its button sending `action` to `target`.
    @MainActor
    package func state(in part: ThreadPart, look: Look, titleFont: TitleFont, target: AnyObject?, action: Selector?) -> EmptyState {
        let (title, body, verb, start): (String, String, String, CommandOutcome?) = switch self {
        case let .none(start): (ThreadWords.noComputer, ThreadWords.noComputerBody, ThreadWords.startComputer, start)
        case .starting: (ThreadWords.startingComputer, ThreadWords.startingComputerBody, ThreadWords.startComputer, .underWay)
        case let .stopped(start):
            (ThreadWords.computerStopped, part == .files ? ThreadWords.computerStoppedBody : ThreadWords.computerStoppedTerminalBody, ThreadWords.startComputer, start)
        case let .failed(reason, start): (ThreadWords.couldNotStart, reason ?? "", Said.tryAgain, start)
        }
        let button = SailButton(verb, kind: .primary, look: look, target: target, action: action)
        if start == .underWay { button.fly(ThreadWords.startingWord) }
        return EmptyState(icon: part == .files ? .folder : .terminal, title: title, body: Self.said(start) ?? body, actions: [button], look: look, titleFont: titleFont)
    }

    /// What became of a start that failed, said in place of the body: the server's words, or that it is not known.
    private static func said(_ start: CommandOutcome?) -> String? {
        switch start {
        case let .refused(words)?: words
        case .unconfirmed?: ThreadWords.notKnownStartedComputer
        case .underWay?, .made?, nil: nil
        }
    }
}

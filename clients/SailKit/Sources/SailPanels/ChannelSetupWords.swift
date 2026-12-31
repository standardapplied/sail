import SailAPI
import SailChat
import SailDesign

/// The words of a channel's Setup, each once: what the page says that Configure and the Environment page do not say already.
public enum ChannelSetupWords {
    public static let title = ChannelPart.setup.said
    public static let template = FoundationWords.template, agents = FoundationWords.agents
    public static let skills = FoundationWords.skills, connectors = FoundationWords.connectors
    /// What each section offers: to a channel with no template and to one with one, and one more of each of the others.
    public static let chooseTemplate = "Choose a template", changeTemplate = "Change template"
    public static let newAgent = AgentFormWords.newAgent, attachSkill = "Attach a skill", addConnector = ConnectorWords.addConnector
    public static let detach = SkillFormWords.detach, openEnvironment = "Open Environment"
    /// An agent that runs, and a connector with nothing wrong.
    public static let on = "On", connected = ConnectorWords.connected
    /// A company skill the channel takes with every other, which cannot be taken off it here.
    public static let everyChannel = FoundationWords.everyChannel
    /// A page with nothing to show or offer.
    public static let empty = "This channel is not set up yet"
    public static let gone = "This channel is gone", goneSaid = "It was archived, or you left it."
    public static let reading = "Reading the channel’s setup", unread = "Sail can’t read the channel’s setup."
    static let templates = "the company’s templates"

    /// The write on its way: "Attaching", "Detaching", "Changing template".
    public static func underWay(_ ask: ChannelSetupAsk) -> String {
        switch ask {
        case .attach: SkillFormWords.attaching
        case .detach: SkillFormWords.detaching
        case .assign: "Changing template"
        }
    }

    /// A pick of what is offered no longer, deleted or taken from the person since its list opened.
    static func notOffered(_ ask: ChannelSetupAsk) -> FieldProblem {
        switch ask {
        case .assign: FieldProblem("That template can no longer be chosen.", remedy: "Choose another one.")
        case .attach, .detach: FieldProblem("That skill can no longer be attached.", remedy: "Choose another one.")
        }
    }

    /// The server's refusal of a write, in its words, with what to do where it says.
    static func refusal(_ error: SailError) -> FieldProblem {
        FieldProblem(ChatWords.refusal(error) ?? error.description, of: error)
    }
}

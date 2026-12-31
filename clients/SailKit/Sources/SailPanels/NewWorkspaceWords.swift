import SailAPI

/// The words of the New workspace form, each once.
public enum NewWorkspaceWords {
    public static let newWorkspace = "New workspace", create = "Create workspace", creating = "Creating"
    /// What a workspace is, under the form's title.
    public static let said = "A thread and a sandbox of your own. The sandbox is kept until you stop keeping it."
    public static let title = "Title", titlePrompt = "Billing service"
    public static let channel = ConnectorWords.channel, template = FoundationWords.template, host = "Runs on"
    /// The two choices that send nothing: the channel's own template, and the machine the server picks.
    public static let channelsTemplate = "The channel’s template", anyHost = "Sail chooses"
    /// What a field whose choices could not be read says in their place, `words` why: "Sail can’t read the machines. Not found."
    static func unread(_ field: NewWorkspaceModel.Field, _ words: String) -> String {
        FoundationWords.unread(field == .host ? FoundationWords.machines : "templates", words)
    }

    static let titleTooLong = FieldProblem("A title is at most \(NewWorkspaceModel.longestTitle) characters.")
    static let channelGone = FieldProblem("You are no longer in that channel.", remedy: "Choose another one.")
    static let templateGone = ChannelSetupWords.notOffered(.assign(""))
    static let hostGone = FieldProblem("That machine can no longer be chosen.", remedy: "Choose another one.")
}

/// Where a terminal's cells end on a screen whose keyboard comes and goes: decided from how the
/// screen stands (who holds the keys, whether a sheet is over it), each time either changes, and
/// never from what the keyboard says of itself. (Waiting for the keyboard's own word that it was
/// back, heard with nothing over the screen, left the cells held whenever that word came while
/// the sheet was still on its way out.)
public enum CellsFoot: Equatable, Sendable {
    /// At the foot of the screen: the terminal holds no keys, whatever the keyboard does.
    case screen
    /// On the keyboard, moving with it.
    case keyboard
    /// Where they ended when a sheet came over the screen: the system takes the keyboard from
    /// under a terminal for as long as a sheet is up, and the program hears no size for it.
    case held

    public init(keys: Bool, covered: Bool) {
        self = !keys ? .screen : covered ? .held : .keyboard
    }
}

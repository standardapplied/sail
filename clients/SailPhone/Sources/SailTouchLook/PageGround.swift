import SailDesign
import SailVT

public extension Look {
    /// The ground every page of the phone stands on: the design's paper (``panel``), as the website's pages do (owner, 27 Dec).
    /// What is raised off it or typed into (a card, a tile, the composer, a sheet, a menu) is the lifted paper (``surface``), so
    /// white means raised, never the default.
    var ground: RGB { panel }
}

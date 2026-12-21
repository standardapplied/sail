/// Sail's mark as numbers, the one shape every client draws: in a 100-unit box the sigma, stroked
/// at 15 with round caps and joins, and the short line over it, stroked at 7. Still, that box stands 25
/// units in on its 150-unit tile (34-unit corners) turned over to ink, the sigma in the tile's ink and
/// the line in flare, as the app's icon has it.
public enum BrandGlyph {
    public static let box = 100.0, sigmaStroke = 15.0, lineStroke = 7.0, tileBox = 150.0, tileRadius = 34.0
    /// How wide the still mark, with its tile, is drawn.
    public static let side = 44.0
    public static let sigma = [LineIcon.Point(80, 28), LineIcon.Point(14, 28), LineIcon.Point(50, 58), LineIcon.Point(14, 88), LineIcon.Point(80, 88)]
    public static let line = [LineIcon.Point(32, 8), LineIcon.Point(68, 8)]
}

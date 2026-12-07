import AppKit
import SailDesign

public extension NSTextField {
    /// The room AppKit keeps either side of a label's words inside its frame: a label is framed
    /// this much wider than its words, so they start where the layout puts them.
    static let labelPadding = 2.0
}

public extension NSWindow {
    /// The height AppKit gives the compact unified title bar and toolbar of a window: the row the
    /// window's buttons stand in.
    static let titleRow = 38.0
}

/// A font with the line height and letter spacing of the style it was made from: text is set from
/// one of these, so the three come from one name and a view multiplies no size into a line.
public struct TextSetting {
    public let font: NSFont
    public let lineHeight: Double
    public let kern: Double

    private init<Face>(_ font: NSFont, _ style: TextStyle<Face>) {
        self.font = font
        lineHeight = style.lineHeight
        kern = style.kern
    }

    public static func interface(_ style: NSFont.InterfaceStyle) -> TextSetting {
        TextSetting(.interface(style), style)
    }

    public static func title(_ style: TextStyle<TextFace.Serif>, _ face: TitleFont) -> TextSetting {
        TextSetting(face.font(style) as NSFont, style)
    }

    public static func mono(_ style: TextStyle<TextFace.Mono>, _ face: LabelFont) -> TextSetting {
        TextSetting(face.font(style) as NSFont, style)
    }

    /// Lines as tall as the style says, each exactly.
    public func lines(_ alignment: NSTextAlignment = .natural) -> NSMutableParagraphStyle {
        let lines = NSMutableParagraphStyle()
        lines.minimumLineHeight = lineHeight
        lines.maximumLineHeight = lineHeight
        lines.alignment = alignment
        return lines
    }

    /// How far below the middle of a line its words sit, set in ``lines()``: TextKit gives a line
    /// taller than its font all the room over the words, where the design's pages (CSS) share it
    /// above and below. A box padded evenly around the lines is raised by this to centre the words.
    public var drop: Double {
        (lineHeight - Double(font.ascender - font.descender + font.leading)) / 2
    }

    /// What an attributed string of this text in `ink` carries: a letter spacing only where the
    /// style has one, so the face's own kerning stands everywhere else.
    public func attributes(_ ink: Tint, alignment: NSTextAlignment = .natural) -> [NSAttributedString.Key: Any] {
        var attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor(ink), .paragraphStyle: lines(alignment)]
        if kern != 0 { attributes[.kern] = kern }
        return attributes
    }

    /// `text` set so, in `ink`.
    public func said(_ text: String, _ ink: Tint, alignment: NSTextAlignment = .natural) -> NSAttributedString {
        NSAttributedString(string: text, attributes: attributes(ink, alignment: alignment))
    }
}

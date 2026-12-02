/// The three faces: Newsreader for titles, the system's face for the interface, JetBrains Mono for
/// labels and code. Each is a type, so a font maker takes the styles of its own face alone and a
/// style set in another face does not compile.
public enum TextFace {
    public enum Serif: Sendable {}
    public enum Sans: Sendable {}
    public enum Mono: Sendable {}
}

/// Regular; medium for links and serif titles; semibold for what is chosen, primary, or a title
/// in a line.
public enum TextWeight: Sendable, CaseIterable {
    case regular, medium, semibold
}

/// How a line of text is set in the face `Face`: its size and line height in points, its weight,
/// and its letter spacing in ems. Text is set by one of these names and never by a size; a call site
/// may change the weight alone, to one of the three the design has.
public struct TextStyle<Face>: Equatable, Sendable {
    public let size: Double
    public let weight: TextWeight
    public let lineHeight: Double
    public let tracking: Double

    private init(_ size: Double, _ weight: TextWeight, lineHeight: Double, tracking: Double = 0) {
        self.size = size
        self.weight = weight
        self.lineHeight = lineHeight
        self.tracking = tracking
    }

    /// This style at another weight.
    public func weighted(_ weight: TextWeight) -> Self {
        Self(size, weight, lineHeight: lineHeight, tracking: tracking)
    }

    /// The letter spacing in points.
    public var kern: Double {
        tracking * size
    }
}

public extension TextStyle where Face == TextFace.Serif {
    /// The welcome's title, once per window.
    static var display: Self { Self(30, .medium, lineHeight: 36) }
    /// A page's title: Workspaces, Account, a project's name.
    static var pageTitle: Self { Self(26, .medium, lineHeight: 32) }
    /// A sheet's or an empty state's title.
    static var title: Self { Self(22, .medium, lineHeight: 28) }
    /// A card's or a section's title inside a page.
    static var heading: Self { Self(18, .medium, lineHeight: 24) }

    /// Every title style under the name the design gives it, largest first.
    static var named: [(name: String, style: Self)] {
        [("display", display), ("page-title", pageTitle), ("title", title), ("heading", heading)]
    }
}

public extension TextStyle where Face == TextFace.Sans {
    /// The conversation: what a person and an agent say.
    static var body: Self { Self(14, .regular, lineHeight: 22) }
    /// The interface's default: row names, button labels, menu items, banner words.
    static var label: Self { Self(13, .regular, lineHeight: 18) }
    /// The chosen row's name, a primary button's label, a banner's title.
    static var labelStrong: Self { label.weighted(.semibold) }
    /// Detail lines, help under a field, small buttons.
    static var small: Self { Self(12, .regular, lineHeight: 16) }
    /// Counts and times beside something else.
    static var micro: Self { Self(11, .regular, lineHeight: 14) }

    /// Every interface style under the name the design gives it, largest first.
    static var named: [(name: String, style: Self)] {
        [("body", body), ("label", label), ("label-strong", labelStrong), ("small", small), ("micro", micro)]
    }
}

public extension TextStyle where Face == TextFace.Mono {
    /// A section's or a field's label, in capitals: the one eyebrow.
    static var eyebrow: Self { Self(10, .medium, lineHeight: 14, tracking: 0.2) }
    /// Inline code, code blocks, commands, paths.
    static var code: Self { Self(12, .regular, lineHeight: 18) }
    /// A key hint: in a keycap, after a button's label, in a tooltip.
    static var key: Self { Self(11, .regular, lineHeight: 14) }

    /// Every mono style under the name the design gives it.
    static var named: [(name: String, style: Self)] {
        [("eyebrow", eyebrow), ("code", code), ("key", key)]
    }
}

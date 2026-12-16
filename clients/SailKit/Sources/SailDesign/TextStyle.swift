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
    /// The welcome's title, once per window: the design's `display`.
    static var display: Self { Self(22, .medium, lineHeight: 28) }
    /// A page's title: Workspaces, Account, a project's name, a document's heading, at `display`.
    static var pageTitle: Self { Self(22, .medium, lineHeight: 28) }
    /// A sheet's or a quiet empty state's title, at `display`.
    static var title: Self { Self(22, .medium, lineHeight: 28) }
    /// A card's or a section's title inside a page: the design's `title`, at the serif's one weight.
    static var heading: Self { Self(15, .medium, lineHeight: 22) }

    /// Every title style under the name the design gives it, largest first.
    static var named: [(name: String, style: Self)] {
        [("display", display), ("page-title", pageTitle), ("title", title), ("heading", heading)]
    }
}

public extension TextStyle where Face == TextFace.Sans {
    /// A panel's title in the interface's face: the side panel's company, a right panel's name: the design's `title`.
    static var panelTitle: Self { Self(15, .semibold, lineHeight: 22) }
    /// The conversation, a document's body: the design's `body`.
    static var body: Self { Self(13, .regular, lineHeight: 20) }
    /// The interface's default for what is pressed or chosen: row names, button labels, tabs, menu items, inputs: the design's
    /// `label`, `body` at 500.
    static var label: Self { Self(13, .medium, lineHeight: 20) }
    /// A card's title, the header's place name, an unread row's title: the design's `heading`.
    static var labelStrong: Self { label.weighted(.semibold) }
    /// Detail lines, help under a field, small buttons, metadata: the design's `small`.
    static var small: Self { Self(12, .regular, lineHeight: 18) }
    /// Counts and times beside something else: `small`, as the design has nothing smaller in a page.
    static var micro: Self { Self(12, .regular, lineHeight: 18) }
    /// The Inbox's count in its badge on the rail, the one number the shell's ruling sets at 10 pt (DESIGN-SYSTEM.md section 4).
    static var railLabel: Self { Self(10, .semibold, lineHeight: 12) }
    /// The rail's icons, system symbols drawn as one set at one size and weight.
    static var railSymbol: Self { Self(17, .medium, lineHeight: 20) }

    /// Every interface style under the name the design gives it, largest first.
    static var named: [(name: String, style: Self)] {
        [("title", panelTitle), ("body", body), ("label", label), ("label-strong", labelStrong), ("small", small), ("micro", micro), ("rail-label", railLabel), ("rail-symbol", railSymbol)]
    }
}

public extension TextStyle where Face == TextFace.Mono {
    /// A page's section head or a board column's head, in capitals: the design's `eyebrow`.
    static var eyebrow: Self { Self(11, .medium, lineHeight: 16, tracking: 0.08) }
    /// Inline code, code blocks, commands, paths, git SHAs: the design's `code`.
    static var code: Self { Self(12, .regular, lineHeight: 18) }
    /// A key hint: in a keycap, after a button's label, in a tooltip; a step under `code`, as a
    /// keycap and a row's hint are measured round it.
    static var key: Self { Self(11, .regular, lineHeight: 14) }

    /// Every mono style under the name the design gives it.
    static var named: [(name: String, style: Self)] {
        [("eyebrow", eyebrow), ("code", code), ("key", key)]
    }
}

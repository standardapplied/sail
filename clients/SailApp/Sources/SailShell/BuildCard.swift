import AppKit
import SailAPI
import SailControls
import SailLook

/// The build card on a new project's page (`buildCard` of the first-impressions page, section 6),
/// drawn from what it is shown (``BuildCardShows``, made from ``WorkspacesModel/BuildCard``) inside
/// the page's list frame, which gives it the surface, its edge and a scroller where the window is too
/// short for it. Its head: Sail's mark drawing itself while the build runs (the error mark once it
/// stopped, a check once it finished), the title over who started it and when,
/// and the time since at the right; then the bar with the step it is on, the groups of steps each
/// done, running, failed or to come, why it stopped in the server's words, and Build Again with what
/// it keeps, or the line at its foot. Every line wraps where it does not fit, so nothing is cut at the
/// least window, and the whole is mirrored right to left.
@MainActor
package final class BuildCard: NSView {
    static let padding = Look.Space.xxl, gap = Look.Space.l, markColumn = 32.0, mark = TilePaint.large, headGap = Look.Space.l
    static let meter = 4.0, barGap = Look.Space.s, row = Look.Size.rowSide, rowGap = Look.Space.xs, iconColumn = 18.0, iconGap = Look.Space.s, icon = 15.0, dot = 8.0
    /// The tinted box's insets and type (the page's `.bsaid`), and the least room the line beside Build
    /// Again keeps before it goes under it.
    static let box = Look.Space.m, againGap = Look.Space.s, beside = 160.0, refusalGap = Look.Space.s
    /// Narrower than this, as at the least window, the card is drawn tighter (rows 24 pt, gaps and its
    /// top and bottom 12 and 16 pt), so a stopped build's Build Again is in view without a scroll.
    static let compact = (width: 420.0, row: Look.Size.rowTree, gap: Look.Space.m, padding: Look.Space.l)

    var look: Look {
        didSet {
            mark.look = look
            spinner.look = look
            again.look = look
            needsDisplay = true
        }
    }

    var onBuildAgain: @MainActor () -> Void = {}
    /// The window is off screen (closed, in the Dock, the app hidden): its time does not tick.
    var away = false {
        didSet { keepTicking() }
    }

    private(set) var build: BuildCardShows?
    let mark: BrandMark
    let spinner: Spinner
    let again: SailButton
    private let titleFont: TitleFont
    private let mono: LabelFont
    /// Redraws the time since the build started, each second while it runs, is read and is on
    /// screen, a scroll's tracking included: not while its section is hidden, nor once a read was
    /// refused.
    private(set) var ticks: Timer? {
        didSet { oldValue?.invalidate() }
    }

    package init(look: Look, titleFont: TitleFont, mono: LabelFont) {
        self.look = look
        self.titleFont = titleFont
        self.mono = mono
        mark = BrandMark(.drawing(label: nil), side: Self.mark, look: look, mono: mono)
        spinner = Spinner(look: look)
        again = SailButton("Build Again", kind: .primary, look: look, target: nil, action: nil)
        super.init(frame: .zero)
        again.target = self
        again.action = #selector(buildAgain(_:))
        for view in [mark, spinner, again] as [NSView] {
            addSubview(view)
        }
    }

    @available(*, unavailable)
    package required init?(coder: NSCoder) {
        nil
    }

    override package var isFlipped: Bool {
        true
    }

    /// Draws `build`: the mark that is drawing keeps drawing, so a read every 2 s never begins its
    /// cycle again.
    package func show(_ build: BuildCardShows) {
        self.build = build
        let running = build.stage == .building
        mark.isHidden = !running
        again.isHidden = !build.buildsAgain
        again.fly(build.asking ? "Building" : nil)
        keepTicking()
        needsLayout = true
        needsDisplay = true
    }

    override package func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        keepTicking()
    }

    override package func viewDidHide() {
        super.viewDidHide()
        keepTicking()
    }

    override package func viewDidUnhide() {
        super.viewDidUnhide()
        keepTicking()
    }

    private func keepTicking() {
        let ticking = window != nil && !away && !isHiddenOrHasHiddenAncestor && build?.stage == .building && build?.refusal.isEmpty == true
        guard ticking != (ticks != nil) else { return }
        guard ticking else {
            ticks = nil
            return
        }
        let timer = Timer(timeInterval: Look.Timing.second, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.needsDisplay = true }
        }
        RunLoop.main.add(timer, forMode: .common)
        ticks = timer
    }

    @objc private func buildAgain(_: Any?) {
        onBuildAgain()
    }

    /// How tall it is at `width`, every line whole.
    package func height(width: Double) -> Double {
        laid(width: width, now: Date()).height
    }

    /// Where each part stands at a width, in the card's reading direction: the bar's fill runs from
    /// its leading end.
    struct Laid {
        var mark = NSRect.zero
        var texts: [(text: NSAttributedString, rect: NSRect)] = []
        var bar: NSRect?
        var filled: NSRect?
        var icons: [(mark: WorkspacesModel.BuildCard.Mark, rect: NSRect)] = []
        var box: NSRect?
        var again: NSRect?
        var height = 0.0

        /// Laid right to left in `width`: each part where it stands measured from the other side.
        func mirrored(_ width: Double) -> Laid {
            let flip = { (rect: NSRect) in NSRect(x: width - Double(rect.maxX), y: Double(rect.minY), width: Double(rect.width), height: Double(rect.height)) }
            var laid = self
            laid.mark = flip(mark)
            laid.texts = texts.map { (text: $0.text, rect: flip($0.rect)) }
            laid.bar = bar.map(flip)
            laid.filled = filled.map(flip)
            laid.icons = icons.map { (mark: $0.mark, rect: flip($0.rect)) }
            laid.box = box.map(flip)
            laid.again = again.map(flip)
            return laid
        }
    }

    func laid(width: Double, now: Date) -> Laid {
        let laid = laidLeftToRight(width: width, now: now)
        return userInterfaceLayoutDirection == .rightToLeft ? laid.mirrored(width) : laid
    }

    private func laidLeftToRight(width: Double, now: Date) -> Laid {
        var laid = Laid()
        guard let build else { return laid }
        let x = Self.padding, room = max(width - 2 * Self.padding, 1)
        let tight = width < Self.compact.width, gap = tight ? Self.compact.gap : Self.gap, rowHeight = tight ? Self.compact.row : Self.row
        let ends = tight ? Self.compact.padding : Self.padding
        var y = ends
        let elapsed = build.startedAt.map { text(WorkspacesModel.BuildCard.elapsed(from: $0, to: build.endedAt ?? now), .mono(.code, mono), look.textSecondary, lines: false) }
        let elapsedWidth = elapsed.map { max(Double(ceil($0.size().width)), Double(ceil(text("00:00", .mono(.code, mono), look.textSecondary, lines: false).size().width))) }
        let wordsX = x + Self.markColumn + Self.headGap, wordsRoom = max(room - Self.markColumn - Self.headGap - (elapsedWidth.map { $0 + Self.headGap } ?? 0), 1)
        let title = text(build.title, .title(.heading, titleFont), look.text)
        let started = build.started.map { text($0, .interface(.label), look.textSecondary) }
        let titleHeight = Self.height(title, wordsRoom), startedHeight = started.map { Self.height($0, wordsRoom) } ?? 0
        let head = max(Self.markColumn, titleHeight + startedHeight)
        laid.mark = NSRect(x: x + (Self.markColumn - Self.mark) / 2, y: y + (head - Self.mark) / 2, width: Self.mark, height: Self.mark)
        let wordsY = y + (head - titleHeight - startedHeight) / 2
        laid.texts.append((title, NSRect(x: wordsX, y: wordsY, width: wordsRoom, height: titleHeight)))
        if let started { laid.texts.append((started, NSRect(x: wordsX, y: wordsY + titleHeight, width: wordsRoom, height: startedHeight))) }
        if let elapsed, let elapsedWidth {
            let height = Self.height(elapsed, elapsedWidth)
            laid.texts.append((elapsed, NSRect(x: x + room - elapsedWidth, y: y + (head - height) / 2, width: elapsedWidth, height: height)))
        }
        y += head
        if let at = build.at {
            y += gap
            laid.bar = NSRect(x: x, y: y, width: room, height: Self.meter)
            let filled = room * min(max(build.done, 0), 1)
            if filled > 0 { laid.filled = NSRect(x: x, y: y, width: filled, height: Self.meter) }
            y += Self.meter + Self.barGap
            let small = TextSetting.interface(.small)
            let said = text(at, small, look.textTertiary, lines: false), atWidth = Double(ceil(said.size().width))
            let atHeight = Self.height(said, room)
            laid.texts.append((said, NSRect(x: x, y: y, width: min(atWidth, room), height: atHeight)))
            if let missed = build.missed.map({ text($0, small, look.textTertiary, lines: false) }) {
                let missedWidth = Double(ceil(missed.size().width))
                if atWidth + Self.againGap + missedWidth <= room {
                    laid.texts.append((missed, NSRect(x: x + room - missedWidth, y: y, width: missedWidth, height: atHeight)))
                } else {
                    let height = Self.height(missed, room)
                    laid.texts.append((missed, NSRect(x: x, y: y + atHeight, width: room, height: height)))
                    y += height
                }
            }
            y += atHeight
        }
        if !build.groups.isEmpty {
            y += gap
            let nameX = x + Self.iconColumn + Self.iconGap, nameRoom = max(room - Self.iconColumn - Self.iconGap, 1)
            for (index, group) in build.groups.enumerated() {
                let ink = switch group.mark {
                case .failed: Tint(look.error)
                case .coming: look.textTertiary
                case .done, .running: look.text
                }
                let name = text(group.name, .interface(.label), ink)
                let nameHeight = Self.height(name, nameRoom), row = max(rowHeight, nameHeight + 2 * Look.Space.xs)
                laid.texts.append((name, NSRect(x: nameX, y: y + (row - nameHeight) / 2, width: nameRoom, height: nameHeight)))
                laid.icons.append((group.mark, NSRect(x: x, y: y + (row - Self.iconColumn) / 2, width: Self.iconColumn, height: Self.iconColumn)))
                y += row + (index == build.groups.count - 1 ? 0 : Self.rowGap)
            }
        }
        if !build.reason.isEmpty {
            y += gap
            let said = reason(build.reason), wordsRoom = max(room - 2 * Self.box, 1), height = Self.height(said, wordsRoom)
            laid.box = NSRect(x: x, y: y, width: room, height: height + 2 * Self.box)
            laid.texts.append((said, NSRect(x: x + Self.box, y: y + Self.box, width: wordsRoom, height: height)))
            y += height + 2 * Self.box
        }
        let foot = build.foot.map { text($0, .interface(.small), look.textTertiary) }
        if build.buildsAgain {
            y += gap
            let size = again.intrinsicContentSize, button = NSRect(x: x, y: y, width: Double(size.width), height: Double(size.height))
            laid.again = button
            let beside = room - Double(size.width) - Self.againGap
            if let foot {
                if beside >= Self.beside {
                    let height = Self.height(foot, beside)
                    laid.texts.append((foot, NSRect(x: button.maxX + Self.againGap, y: y + max((Double(size.height) - height) / 2, 0), width: beside, height: height)))
                    y += max(Double(size.height), height)
                } else {
                    let height = Self.height(foot, room)
                    laid.texts.append((foot, NSRect(x: x, y: button.maxY + Self.refusalGap, width: room, height: height)))
                    y = button.maxY + Self.refusalGap + height
                }
            } else {
                y += Double(size.height)
            }
        } else if let foot {
            y += gap
            let height = Self.height(foot, room)
            laid.texts.append((foot, NSRect(x: x, y: y, width: room, height: height)))
            y += height
        }
        if !build.refusal.isEmpty {
            y += Self.againGap
            let said = refusal(build.refusal), height = Self.height(said, room)
            laid.texts.append((said, NSRect(x: x, y: y, width: room, height: height)))
            y += height
        }
        laid.height = (y + ends).rounded(.up)
        return laid
    }

    /// The server's reason in its bold, then what to do, a line each under it.
    private func reason(_ lines: [String]) -> NSAttributedString {
        let said = NSMutableAttributedString(attributedString: text(lines[0], .interface(.small.weighted(.semibold)), look.text))
        for line in lines.dropFirst() {
            said.append(text("\n" + line, .interface(.small), look.textSecondary, before: 3))
        }
        return said
    }

    /// A refusal as one under a field is said: its sentence in the error's ink, then what to do.
    private func refusal(_ lines: [String]) -> NSAttributedString {
        let said = NSMutableAttributedString(attributedString: text(lines[0], .interface(.small), Tint(look.error)))
        for line in lines.dropFirst() {
            said.append(text("\n" + line, .interface(.small), look.textSecondary))
        }
        return said
    }

    /// `words` set as `text` in `ink`, in lines as tall as its style says; with no `lines`, a word
    /// measured on one line at its font's own height, which its frame centres.
    private func text(_ words: String, _ text: TextSetting, _ ink: Tint, lines: Bool = true, before: Double = 0) -> NSAttributedString {
        var attributes = text.attributes(ink)
        let style = lines ? text.lines() : NSMutableParagraphStyle()
        style.baseWritingDirection = userInterfaceLayoutDirection == .rightToLeft ? .rightToLeft : .leftToRight
        style.lineBreakMode = .byWordWrapping
        style.paragraphSpacingBefore = before
        attributes[.paragraphStyle] = style
        return NSAttributedString(string: words, attributes: attributes)
    }

    static func height(_ text: NSAttributedString, _ width: Double) -> Double {
        Double(ceil(text.boundingRect(with: NSSize(width: width, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading]).height))
    }

    override package func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsLayout = true
    }

    override package func layout() {
        super.layout()
        LayoutPasses.ran(in: self)
        let laid = laid(width: Double(bounds.width), now: Date())
        mark.frame = laid.mark
        if let button = laid.again { again.frame = again.frame(forAlignmentRect: button) }
        let running = laid.icons.first { $0.mark == .running }?.rect
        spinner.isHidden = running == nil
        if let running {
            let side = Double(spinner.intrinsicContentSize.width)
            spinner.frame = NSRect(x: running.midX - side / 2, y: running.midY - side / 2, width: side, height: side)
        }
    }

    override package func draw(_: NSRect) {
        guard let build else { return }
        let laid = laid(width: Double(bounds.width), now: Date())
        switch build.stage {
        case .building: break
        case .done: Draw.icon(.check, in: laid.mark, ink: Tint(look.success))
        case .failed, .unstarted: Draw.icon(.error, in: laid.mark, ink: Tint(look.error))
        }
        if let bar = laid.bar { Draw.box(bar, radius: Look.Corner.full(Self.meter), fill: look.fillHover, edge: nil) }
        if let filled = laid.filled { Draw.box(filled, radius: Look.Corner.full(Self.meter), fill: Tint(build.stage == .failed ? look.error : look.accent), edge: nil) }
        for (mark, rect) in laid.icons {
            let icon = NSRect(x: rect.midX - Self.icon / 2, y: rect.midY - Self.icon / 2, width: Self.icon, height: Self.icon)
            switch mark {
            case .done: Draw.icon(.check, in: icon, ink: Tint(look.success))
            case .failed: Draw.icon(.close, in: icon, ink: Tint(look.error))
            case .coming:
                let dot = NSBezierPath(ovalIn: NSRect(x: rect.midX - Self.dot / 2, y: rect.midY - Self.dot / 2, width: Self.dot, height: Self.dot).insetBy(dx: 0.5, dy: 0.5))
                NSColor(look.separatorStrong).setStroke()
                dot.lineWidth = 1
                dot.stroke()
            case .running: break
            }
        }
        if let box = laid.box {
            let paint = BannerPaint(.error, look: look)
            Draw.box(box, radius: Look.Corner.panel, fill: Tint(paint.fill), edge: paint.edge)
        }
        for (text, rect) in laid.texts {
            text.draw(with: rect, options: [.usesLineFragmentOrigin, .usesFontLeading])
        }
    }
}

/// What a build card draws: its stage, its title over who started it and when, the time it ran,
/// the bar by its step of its steps, its groups each marked, why it stopped and what to do, whether
/// Build Again is offered and asked, a refusal of the build asked, and the line at its foot. Made from
/// the Workspaces page's card; a done build, which that page never shows, is drawn with a check.
package struct BuildCardShows: Equatable {
    package enum Stage: Equatable {
        case building, done, failed, unstarted
    }

    package struct Group: Equatable {
        package let name: String
        package let mark: WorkspacesModel.BuildCard.Mark

        package init(_ name: String, _ mark: WorkspacesModel.BuildCard.Mark) {
            self.name = name
            self.mark = mark
        }
    }

    package var stage: Stage
    package var title: String
    package var started: String?
    package var startedAt: Date?
    package var endedAt: Date?
    package var done: Double
    package var at: String?
    package var missed: String?
    package var groups: [Group]
    package var reason: [String]
    package var buildsAgain: Bool
    package var asking: Bool
    package var refusal: [String]
    package var foot: String?

    package init(
        stage: Stage, title: String, started: String? = nil, startedAt: Date? = nil, endedAt: Date? = nil, done: Double = 0, at: String? = nil, missed: String? = nil,
        groups: [Group] = [], reason: [String] = [], buildsAgain: Bool = false, asking: Bool = false, refusal: [String] = [], foot: String? = nil
    ) {
        self.stage = stage
        self.title = title
        self.started = started
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.done = done
        self.at = at
        self.missed = missed
        self.groups = groups
        self.reason = reason
        self.buildsAgain = buildsAgain
        self.asking = asking
        self.refusal = refusal
        self.foot = foot
    }

    /// Everything it says but the time, a line each, in the order it is drawn, as the drive reads it: Build Again by its title, or
    /// by its word in flight.
    package var lines: [String] {
        let marks = groups.map { group in
            let mark = switch group.mark {
            case .done: "done"
            case .running: "running"
            case .failed: "failed"
            case .coming: "to come"
            }
            return "\(group.name) · \(mark)"
        }
        let again = buildsAgain ? [asking ? TemplateWords.building : "Build Again"] : []
        return [title, started, [at, missed].compactMap(\.self).joined(separator: " · ")].compactMap(\.self).filter { !$0.isEmpty } + marks + reason + again + [foot].compactMap(\.self) + refusal
    }

    /// The Workspaces page's `card`, as it is drawn.
    package init(_ card: WorkspacesModel.BuildCard) {
        let stage: Stage = switch card.stage {
        case .building: .building
        case .failed: .failed
        case .unstarted: .unstarted
        }
        self.init(
            stage: stage, title: card.title, started: card.started, startedAt: card.startedAt, endedAt: card.endedAt, done: card.done, at: card.at, missed: card.missed,
            groups: card.groups.map { Group($0.name, $0.mark) }, reason: card.reason, buildsAgain: card.buildsAgain, asking: card.asking, refusal: card.refusal, foot: card.foot
        )
    }
}

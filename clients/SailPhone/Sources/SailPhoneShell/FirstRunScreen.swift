import SailAPI
import SailDesign
import SailTouch
import UIKit

/// First run, the Mac's welcome on a phone: Welcome with the control plane's address, Enroll with a
/// ticket, and Welcome back with the passkey, each under Sail's mark. It draws what the kit's steps
/// leave and decides nothing: a stage under way holds the primary with its word, a refusal stands
/// under the field it is about (on Welcome back, over the primary) with its remedy, and the primary
/// and the screen's link sit over the keyboard, which is down on a screen with no field.
@MainActor
public final class FirstRunScreen: UIViewController {
    public let steps: WelcomeFlow
    public let address: TouchField
    public let ticket: TouchField
    public let primary: TouchButton
    public private(set) var link: TouchLink?
    public private(set) var change: TouchLink?

    private let type: TouchType
    private let mark = Mark()
    private let heading: UILabel
    private let lede: UILabel
    private let chip = UIStackView()
    private let host: UILabel
    private let banner: UILabel
    private let said = UIStackView()
    private let note: UILabel
    private let other = UIStackView()
    private let centred = UIStackView()
    private let before: UILabel
    /// Whether a refusal stood when last drawn: a new one is felt once.
    private var refused = false

    public init(steps: WelcomeFlow, type: TouchType) {
        self.steps = steps
        self.type = type
        let address = Welcome.addressField, ticket = Welcome.ticketField
        self.address = TouchField(label: address.label, placeholder: address.placeholder, secure: address.secure, type: type)
        self.ticket = TouchField(label: ticket.label, placeholder: ticket.placeholder, secure: ticket.secure, type: type)
        primary = TouchButton(steps.welcome.primary, .primary, type: type)
        heading = type.title("", .pageTitle)
        lede = type.words("", .body) { $0.textSecondary }
        host = type.code { $0.textSecondary }
        banner = type.words("", .small) { $0.textSecondary }
        note = type.words("", .small) { $0.textSecondary }
        before = type.words("", .small) { $0.textSecondary }
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("FirstRunScreen is made in code")
    }

    /// Everything the screen says now, a line each, as a drive reads it.
    public var text: [String] {
        let welcome = steps.welcome
        let shown = [welcome.title, welcome.lede, welcome.screen == .address ? nil : welcome.host, welcome.banner, welcome.note?.words, welcome.cancelled]
        return (shown + welcome.said.map(Optional.some)).compactMap { $0 }.filter { !$0.isEmpty }
    }

    override public func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .ground { $0.canvas }
        chip.spacing = Look.Space.s
        chip.alignment = .center
        chip.addArrangedSubview(Icon(.cloud, side: FieldSize.mark))
        chip.addArrangedSubview(host)
        /// One line each: words that wrap have no width of their own, and a row of them was laid
        /// out one way at one launch and another at the next.
        for words in [host, before] {
            words.numberOfLines = 1
            words.setContentHuggingPriority(.required, for: .horizontal)
        }
        host.lineBreakMode = .byTruncatingMiddle
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (screen: FirstRunScreen, _) in screen.stackLinks() }
        stackLinks()
        let change = TouchLink(Welcome.changeLink, type: type) { [unowned self] in changed() }
        self.change = change
        chip.addArrangedSubview(change)
        said.axis = .vertical
        said.spacing = FieldSize.gap
        let column = UIStackView(arrangedSubviews: [mark.atLeading(), heading, lede, chip.atLeading(), address, ticket, banner])
        column.axis = .vertical
        column.spacing = Look.Space.l
        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.keyboardDismissMode = .interactive
        scroll.alwaysBounceVertical = true
        scroll.addSubview(column)
        other.spacing = Look.Space.s
        other.alignment = .center
        other.addArrangedSubview(before)
        centred.addArrangedSubview(other)
        centred.axis = .vertical
        centred.alignment = .center
        let foot = UIStackView(arrangedSubviews: [said, note, primary, centred])
        foot.axis = .vertical
        foot.spacing = Look.Space.m
        foot.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)
        view.addSubview(foot)
        column.translatesAutoresizingMaskIntoConstraints = false
        let margins = view.layoutMarginsGuide, content = scroll.contentLayoutGuide
        view.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 0, leading: Look.Space.xxl, bottom: 0, trailing: Look.Space.xxl)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor), scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor), scroll.bottomAnchor.constraint(equalTo: foot.topAnchor, constant: -Look.Space.m),
            column.topAnchor.constraint(equalTo: content.topAnchor, constant: Look.Space.x3l), column.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            content.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor),
            foot.leadingAnchor.constraint(equalTo: column.leadingAnchor), foot.trailingAnchor.constraint(equalTo: column.trailingAnchor),
            foot.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor, constant: -Look.Space.l),
        ])
        column.keepReadable(in: margins)
        primary.addAction(UIAction { [unowned self] _ in proceed() }, for: .touchUpInside)
        address.onReturn = { [unowned self] in proceed() }
        ticket.onReturn = { [unowned self] in proceed() }
        address.onEdit = { [unowned self] in steps.addressEdited() }
        steps.onChange = { [weak self] claim in self?.render(claim: claim) }
        render(claim: false)
    }

    /// The primary, whichever screen it is on.
    public func proceed() {
        switch steps.welcome.screen {
        case .address: steps.reach(address.input.text ?? "")
        case .ticket:
            steps.createPasskey { [input = ticket.input] in
                defer { input.text = "" }
                return input.text ?? ""
            }
        case .back: steps.signInWithPasskey()
        }
    }

    private func changed() {
        guard let typed = steps.change() else { return }
        address.input.text = typed
        address.input.becomeFirstResponder()
        address.input.selectAll(nil)
    }

    /// At the accessibility text sizes the question stands over its link, where a row would cut it.
    private func stackLinks() {
        other.axis = traitCollection.preferredContentSizeCategory.isAccessibilityCategory ? .vertical : .horizontal
    }

    private func follow() {
        switch steps.welcome.screen {
        case .address: break
        case .ticket: steps.signInWithPasskey()
        case .back: steps.enrollInstead()
        }
    }

    private func render(claim: Bool) {
        let welcome = steps.welcome, screen = welcome.screen, busy = welcome.stage != nil
        heading.text = welcome.title
        lede.text = welcome.lede
        chip.superview?.isHidden = screen == .address
        host.text = welcome.host
        change?.isEnabled = !busy
        for (field, shown) in [(address, screen == .address), (ticket, screen == .ticket)] {
            field.isHidden = !shown
            if !shown { field.input.resignFirstResponder() }
            guard shown, let words = welcome.field else { continue }
            field.help = welcome.cancelled ?? words.help
            field.refusal = welcome.said
            field.isEnabled = !busy || welcome.stage == .connecting
        }
        banner.text = welcome.banner
        banner.isHidden = welcome.banner == nil
        said.arrangedSubviews.forEach { $0.removeFromSuperview() }
        if screen == .back {
            for (index, line) in (welcome.cancelled.map { [$0] } ?? welcome.said).enumerated() {
                let refused = index == 0 && welcome.cancelled == nil
                said.addArrangedSubview(type.words(line, .small) { refused ? Tint($0.error) : $0.textSecondary })
            }
        }
        said.isHidden = said.arrangedSubviews.isEmpty
        note.text = welcome.note?.words
        note.isHidden = welcome.note == nil
        primary.title = welcome.busyWord ?? welcome.primary
        primary.busy = busy
        link?.removeFromSuperview()
        link = nil
        before.text = welcome.other?.before
        centred.isHidden = welcome.other == nil || busy
        if let words = welcome.other {
            let link = TouchLink(words.link, type: type) { [unowned self] in follow() }
            other.addArrangedSubview(link)
            self.link = link
        }
        if claim, !busy { (screen == .address ? address : screen == .ticket ? ticket : nil)?.input.becomeFirstResponder() }
        if welcome.refusal != nil, !refused { UINotificationFeedbackGenerator().notificationOccurred(.error) }
        refused = welcome.refusal != nil
    }
}

import SailAPI
import SailDesign
import SailTouch
import SailWorkbench
import UIKit

/// New Session on the phone, a sheet over a workspace's page: what the Mac's panel offers, from
/// the same model (``NewSession``), laid out for a thumb. Its kinds are rows, the chosen one with
/// the ink check, each saying how it signs in or why it does not start; under them the chosen
/// harness's Form, Mode and Sign in, a row each that opens the kit's picker, with the server's
/// words for the mode and the sign-in under them, or its refusal and what mends it; and one
/// primary at the foot, where the thumb is, which starts the choice or opens the Shell, and is
/// away where nothing starts. A workspace that offers nothing says why in the server's sentence,
/// with Open Shell where it still opens as one. It goes with a swipe down, or once it starts. A workspace
/// that is stopped says so first, as a fact: starting a session starts it.
@MainActor
public final class NewSessionSheet: UIViewController, PartingSheet {
    public let list: TouchList
    public let primary: TouchButton
    public private(set) var content: NewSession.Content
    /// The picker of a Form, Mode or Sign in row, while it is up.
    public private(set) weak var picker: PickerSheet?
    /// The primary started a harness or, nil, the Shell: the person's starts remember it.
    public var onStart: @MainActor (AgentStart?, ModeMemory) -> Void = { _, _ in }
    /// Open Shell on a workspace that starts no agent for the person.
    public var onShell: @MainActor () -> Void = {}
    public var onGone: @MainActor () -> Void = {}
    /// How tall what it says is in the width it has, its primary and the room around it
    /// included: what its sheet rises to, so no word of it is under the primary.
    public private(set) var height = 0.0

    private let heading: UILabel
    private let workspace: String
    private let type: TouchType

    public init(_ content: NewSession.Content, workspace: String, type: TouchType) {
        self.content = content
        self.workspace = workspace
        self.type = type
        let title = NewSessionWords.title(workspace)
        heading = type.title("\(title.lead) \(title.place)", .title)
        list = TouchList(type: type)
        primary = TouchButton("", .primary, type: type)
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("NewSessionSheet is made in code")
    }

    /// Everything it says, a line each, as a drive reads it.
    public var text: [String] {
        let listed = list.groups.flatMap { group in
            [group.head].compactMap(\.self) + group.rows.map { [$0.content.name, $0.content.end, $0.content.detail].compactMap(\.self).joined(separator: " · ") } + group.words
        }
        return [heading.text ?? ""] + listed + (primary.isHidden ? [] : [primary.title])
    }

    /// `full`, the answer that read the workspace's sign-ins, lands after the sheet opened on
    /// `quick`: shown as the kit rules (``NewSession/Content/reading(_:over:preference:)``).
    public func read(_ full: WorkspaceAgents, over quick: WorkspaceAgents, preference: FormPreference) {
        guard let read = content.reading(full, over: quick, preference: preference) else { return }
        content = read
        show()
    }

    override public func viewDidLoad() {
        super.viewDidLoad()
        heading.translatesAutoresizingMaskIntoConstraints = false
        primary.translatesAutoresizingMaskIntoConstraints = false
        [heading, list, primary].forEach(view.addSubview)
        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            heading.topAnchor.constraint(equalTo: safe.topAnchor, constant: Look.Space.xxl), heading.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: Look.Space.l),
            heading.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -Look.Space.l),
            list.topAnchor.constraint(equalTo: heading.bottomAnchor, constant: Look.Space.s), list.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            list.trailingAnchor.constraint(equalTo: view.trailingAnchor), list.bottomAnchor.constraint(equalTo: primary.topAnchor, constant: -Look.Space.m),
            primary.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: Look.Space.l), primary.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -Look.Space.l),
            primary.bottomAnchor.constraint(equalTo: safe.bottomAnchor, constant: -Look.Space.m),
        ])
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (sheet: NewSessionSheet, _) in sheet.view.setNeedsLayout() }
        primary.addAction(UIAction { [unowned self] _ in pressed() }, for: .touchUpInside)
        show()
    }

    /// Gone for good, and so said to whoever is under it. Its own picker over it is not its going.
    override public func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        guard presentedViewController == nil else { return }
        onGone()
    }

    override public func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard let sheet = sheetPresentationController, view.bounds.width > 0 else { return }
        let measured = TouchSheet.height(of: heading, over: list, in: Double(view.bounds.width)) + 2 * Look.Space.m + Double(primary.bounds.height)
        guard measured != height else { return }
        height = measured
        TouchSheet.fit(sheet, to: measured)
    }

    private func show() {
        defer { viewIfLoaded?.setNeedsLayout() }
        switch content {
        case let .refused(sentence, remedy, shell):
            list.show([TouchList.Group(words: [sentence, remedy].compactMap(\.self))])
            offer(shell ? NewSessionWords.openShell : nil)
        case let .offered(panel):
            let kinds = panel.choices.map { choice -> TouchRow in
                var row = TouchRow.Content(name: panel.name(of: choice))
                row.detail = line(of: choice, in: panel)
                row.checked = choice == panel.chosen
                return TouchRow(row, type: type) { [unowned self] in change { $0.choose(choice) } }
            }
            let stopped = panel.agents.running ? [] : [TouchList.Group(words: [NewSessionWords.stopped(workspace)])]
            list.show(stopped + [TouchList.Group(rows: kinds)] + options(of: panel))
            offer(NewSessionWords.primary(panel.readiness))
        }
    }

    /// The primary says `words`; with none it is away, since nothing starts.
    private func offer(_ words: String?) {
        primary.title = words ?? ""
        primary.isHidden = words == nil
    }

    private func line(of choice: NewSession.Choice, in panel: NewSession) -> String {
        guard case let .harness(harness) = choice, let offer = panel.offer(harness) else { return NewSessionWords.shellLine(workspace) }
        return NewSessionWords.line(offer, way: panel.way(of: harness) ?? .signIn)
    }

    /// The chosen harness under its name: why it does not start, or its Form (where it opens in
    /// more than one), Mode and Sign in, then the server's words for the mode and the sign-in.
    /// What a person must do first is said at once: a sheet has the room the Mac's panel keeps
    /// behind Learn more.
    private func options(of panel: NewSession) -> [TouchList.Group] {
        guard case let .harness(harness) = panel.chosen, let offer = panel.offer(harness) else { return [] }
        if case let .refused(refusal) = panel.readiness {
            return [TouchList.Group(head: offer.display, words: [refusal.message, NewSessionWords.remedy(refusal)].compactMap(\.self))]
        }
        var rows: [TouchRow] = [], words: [String] = []
        let forms = NewSessionWords.formsShown(panel.forms(of: harness)), form = panel.form(of: harness) ?? .terminal
        if forms.count > 1 {
            rows.append(row(NewSessionWords.form, NewSessionWords.formWord(form), among: forms.map { Option(name: NewSessionWords.formWord($0), chosen: $0 == form, pick: .form($0)) }))
        }
        let modes = panel.modes(of: harness), mode = panel.mode(of: harness) ?? offer.modeDefault
        if let current = modes.first(where: { $0.mode == mode }) {
            let offered = modes.map { Option(name: $0.label, detail: $0.about, chosen: $0.mode == mode, pick: .mode($0.mode)) }
            rows.append(row(panel.risky ? NewSessionWords.modeWarning : NewSessionWords.mode, current.label, among: offered))
            words.append(current.about)
        }
        let way = panel.way(of: harness) ?? .signIn
        let ways = NewSessionWords.ways(offer).map { Option(name: $0.name, chosen: $0.way == way, pick: .way($0.way)) }
        rows.append(row(NewSessionWords.signIn, NewSessionWords.way(offer, way), among: ways))
        words += [NewSessionWords.signInHelp(offer, way: way, form: form), NewSessionWords.more(offer, way: way)].compactMap(\.self)
        return [TouchList.Group(head: offer.display, rows: rows, words: words.filter { !$0.isEmpty })]
    }

    private enum Pick: Sendable {
        case form(SessionForm), mode(String), way(Way)
    }

    private struct Option: Sendable {
        let name: String
        var detail: String?
        let chosen: Bool
        let pick: Pick
    }

    /// A row named `name` saying `value`, which opens a picker of `options` where there is more
    /// than one to choose among; with one, it only says it.
    private func row(_ name: String, _ value: String, among options: [Option]) -> TouchRow {
        var content = TouchRow.Content(name: name)
        content.end = value
        content.opens = options.count > 1
        guard content.opens else { return TouchRow(content, type: type, tapped: nil) }
        return TouchRow(content, type: type) { [unowned self] in pick(name, among: options) }
    }

    private func pick(_ title: String, among options: [Option]) {
        guard presentedViewController == nil else { return }
        let sheet = PickerSheet(title: title, type: type)
        sheet.show(options.map { option in
            var content = TouchRow.Content(name: option.name)
            content.detail = option.detail
            content.checked = option.chosen
            return content
        })
        sheet.onPick = { [unowned self] index in
            let pick = options[index].pick
            change { panel in
                switch pick {
                case let .form(form): panel.choose(form: form)
                case let .mode(mode): panel.choose(mode: mode)
                case let .way(way): panel.choose(way: way)
                }
            }
        }
        picker = sheet
        TouchSheet.present(sheet, from: self)
    }

    private func change(_ change: (inout NewSession) -> Void) {
        guard case var .offered(panel) = content else { return }
        change(&panel)
        content = .offered(panel)
        show()
    }

    /// The primary: the chosen harness started or the Shell opened, told once the sheet has gone,
    /// so what it opens is not put under a sheet on its way out.
    private func pressed() {
        switch content {
        case .refused:
            leave { [onShell] in onShell() }
        case var .offered(panel):
            let start = panel.start()
            guard start != nil || panel.readiness == .shell else { return }
            let memory = panel.memory
            leave { [onStart] in onStart(start, memory) }
        }
    }

    private func leave(_ then: @escaping @MainActor () -> Void) {
        guard !isBeingDismissed else { return }
        guard presentingViewController != nil else { return then() }
        dismiss(animated: true, completion: then)
    }
}

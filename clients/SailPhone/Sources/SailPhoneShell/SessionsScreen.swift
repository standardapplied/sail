import SailChat
import SailDesign
import SailTouch
import SailWorkbench
import UIKit

/// Every live session of the person, across their workspaces, as the kit's list groups them: the
/// chats that need them first and marked, those working, then the rest. A chat's row opens it; a
/// terminal is listed, and its group says once where terminals open for now. Its tab counts the
/// chats that need the person. It asks again each time it comes into sight, so a chat the person
/// watched end, or answered, is not listed as it was; a pull asks again too.
@MainActor
public final class SessionsScreen: UIViewController {
    public static let title = "Sessions"

    public let list: TouchList
    public let desk: SessionsDesk
    public private(set) var avatar: Avatar?
    public var onAccount: @MainActor () -> Void = {}
    public var onOpen: @MainActor (SessionLine) -> Void = { _ in }

    private let type: TouchType

    public init(desk: SessionsDesk, type: TouchType) {
        self.desk = desk
        self.type = type
        list = TouchList(type: type)
        super.init(nibName: nil, bundle: nil)
        title = Self.title
        desk.onChange = { [weak self] in self?.render() }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("SessionsScreen is made in code")
    }

    /// Everything the list says now, a line each, as a drive reads it.
    public var text: [String] {
        list.groups.flatMap { group in [group.head].compactMap { $0 } + group.rows.map { [$0.content.name, $0.content.detail].compactMap { $0 }.joined(separator: " · ") } + group.words }
    }

    override public func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .ground { $0.canvas }
        view.addSubview(list)
        list.fill(view)
        list.onRefresh = { [unowned self] in await desk.ask().value }
        render()
    }

    override public func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        desk.ask()
    }

    /// Who is signed in changed: their initial in the bar.
    public func show(person initial: String?) {
        avatar = TouchBar.account(initial, on: self, type: type) { [unowned self] in onAccount() }
    }

    /// The tab's count is told whether or not the screen was ever opened; the rows only once it is.
    private func render() {
        let sessions = desk.list
        navigationController?.tabBarItem.badgeValue = sessions.needsYou > 0 ? "\(sessions.needsYou)" : nil
        guard isViewLoaded else { return }
        let groups = sessions.groups.map { group in
            TouchList.Group(head: "\(group.head) \(group.lines.count)", rows: group.lines.map(row), words: group.head == SessionsList.terminals ? [SessionLine.terminalsOnTheMac] : [])
        }
        list.show(groups + (sessions.words.map { [TouchList.Group(words: [$0])] } ?? []))
    }

    /// What a row says of `line`, here and wherever sessions are listed: its name, where it
    /// runs under it, and before it the mark of a chat that needs the person or is working.
    static func content(of line: SessionLine) -> TouchRow.Content {
        var content = TouchRow.Content(name: line.name)
        content.detail = line.spot
        content.opens = line.chat != nil
        switch line.chat?.state {
        case .known(.needsYou)?: content.lead = .needsYou
        case .known(.working)?: content.lead = .working
        default: break
        }
        return content
    }

    private func row(_ line: SessionLine) -> TouchRow {
        let content = Self.content(of: line)
        var tapped: (@MainActor () -> Void)?
        if line.chat != nil { tapped = { [unowned self] in onOpen(line) } }
        return TouchRow(content, type: type, tapped: tapped)
    }
}

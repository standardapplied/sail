import AppKit
import SailAPI
import SailControls
import SailLook
import SailSession

/// Home's side panel (``SidePanel``): the company's name in its title row, New thread at its end, off saying why with no channel or
/// while the store does not ask; for an admin of a company the server names none of, Name this company in the title's place. Under
/// it a Channels head with `+` (New channel) and a row a channel (``ChannelRow``), as the server lists them, in full ink while
/// something in it is unread, the one shown chosen; a channel being created dimmed until the server answers.
@MainActor
package final class HomePanel: SidePanel {
    var onChoose: @MainActor (String) -> Void = { _ in }
    var onNewChannel: @MainActor () -> Void = {}
    var onCompose: @MainActor () -> Void = {}
    var onNameCompany: @MainActor () -> Void = {}

    /// The company the title says.
    package var company = Company.unnamed {
        didSet { if company != oldValue { showTitle() } }
    }

    /// Whether the person may name the company: an admin's, while the server names it none.
    package var namesCompany = false {
        didSet { if namesCompany != oldValue { showTitle() } }
    }

    /// New Thread, the title row's action.
    package var compose: SailButton {
        action
    }

    /// New Channel, at the Channels head.
    package let newChannel: SailButton
    /// Name this company, in the title's place while it is offered.
    package let nameCompany: SailButton
    /// Each channel's row as drawn, in order.
    package private(set) var rows: [(id: String, row: ChannelRow)] = []
    private var drawing = false
    private let mono: LabelFont

    package init(look: Look, mono: LabelFont, defaults: UserDefaults) {
        self.mono = mono
        newChannel = SailButton(icon: .plus, label: ChannelWords.newChannel, kind: .quiet, size: .row, look: look, target: nil, action: nil)
        nameCompany = SailButton(CompanyWords.nameCompany, kind: .quiet, size: .small, look: look, target: nil, action: nil)
        let compose = SailButton(icon: .compose, label: ChannelWords.newThread, kind: .quiet, size: .small, look: look, target: nil, action: nil)
        super.init(title: Company.unnamed.name, action: compose, look: look, mono: mono, defaults: defaults)
        newChannel.target = self
        newChannel.action = #selector(askNewChannel(_:))
        compose.target = self
        compose.action = #selector(pressCompose(_:))
        nameCompany.target = self
        nameCompany.action = #selector(askName(_:))
        nameCompany.isHidden = true
        addSubview(nameCompany)
        list.onChoose = { [weak self] id in
            guard let self, !drawing, let id else { return }
            onChoose(id)
        }
        show([], chosen: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    private func showTitle() {
        heading.stringValue = company.name
        heading.isHidden = namesCompany
        nameCompany.isHidden = !namesCompany
        needsLayout = true
    }

    /// Its rows: the Channels head, then `entries`, the row `chosen` chosen: only rows that changed are made again.
    package func show(_ entries: [SidebarEntry], chosen: String?) {
        let channels: [(id: String, row: ChannelRow)] = entries.map { entry in
            switch entry {
            case let .channel(channel): (channel.id, ChannelRow(name: channel.name, unread: channel.unread, agentsPaused: channel.agentsPaused))
            case let .creating(clientID, name, unconfirmed): (clientID.rawValue, ChannelRow(name: name, pending: true, unconfirmed: unconfirmed))
            }
        }
        if list.entries.isEmpty || channels.map(\.id) != rows.map(\.id) || channels.map(\.row) != rows.map(\.row) {
            let before = Dictionary(rows.map { ($0.id, $0.row) }, uniquingKeysWith: { first, _ in first })
            let changed = Set(channels.filter { row in before[row.id].map { $0 != row.row } ?? false }.map(\.id))
            drawing = true
            list.apply(items(channels), changed: changed)
            drawing = false
            rows = channels
            needsLayout = true
        }
        guard list.chosen != chosen else { return }
        drawing = true
        list.select(chosen)
        drawing = false
    }

    private func items(_ channels: [(id: String, row: ChannelRow)]) -> [SailList.Entry] {
        [.head(ShellWords.channels, count: nil, action: newChannel)] + channels.map { .item(SidebarRowCell.item(id: $0.id, $0.row, look: look, mono: mono)) }
    }

    @objc private func askNewChannel(_: Any?) {
        onNewChannel()
    }

    @objc private func pressCompose(_: Any?) {
        onCompose()
    }

    @objc private func askName(_: Any?) {
        onNameCompany()
    }

    override func relook() {
        newChannel.look = look
        nameCompany.look = look
        list.recolour(items(rows), look: look)
    }

    /// Name this company stands where the title does, as wide as its words.
    override package func layout() {
        super.layout()
        let size = nameCompany.intrinsicContentSize, title = titleBox
        let box = NSRect(x: Double(title.minX), y: ((Self.header - Double(size.height)) / 2).rounded(.down), width: min(Double(size.width), Double(title.width)), height: Double(size.height))
        nameCompany.frame = nameCompany.frame(forAlignmentRect: reading(box))
    }
}

import AppKit
import SailLook

/// A channel's members in its header (``ChannelMembers``): one quiet small button, the people icon
/// and how many people are in the channel, named Members on hover. A press opens the list of them
/// in the floating box (``Picker``), hung under the button, its trailing edge on the button's: the
/// people under their eyebrow, the person themself first with You at the row's end, then the
/// agents under theirs, each for the person it acts for; a long name cut at its end; and, while
/// people can be added (``adds``), Add People at its end, apart, which tells ``onAddPeople``. The
/// button stays pressed while the list is open; a press on it again, a click outside or Escape
/// closes it.
@MainActor
public final class MembersButton: NSObject {
    public let button: SailButton
    package let picker: Picker

    public var members: ChannelMembers {
        didSet {
            guard members != oldValue else { return }
            button.title = members.said
            picker.relist(Self.items(members, adds: adds))
        }
    }

    /// Whether Add People is offered: the members are known, and the app still asks the server.
    public var adds = false {
        didSet { if adds != oldValue { picker.relist(Self.items(members, adds: adds)) } }
    }

    /// Add People chosen.
    public var onAddPeople: @MainActor () -> Void = {}

    public var look: Look {
        didSet {
            button.look = look
            picker.look = look
        }
    }

    public init(_ members: ChannelMembers, look: Look, mono: LabelFont) {
        self.members = members
        self.look = look
        button = SailButton(members.said, kind: .quiet, size: ChannelHeaderMeasure.control, icon: .people, look: look, target: nil, action: nil)
        picker = Picker(look: look, mono: mono)
        super.init()
        picker.side = .under
        button.target = self
        button.action = #selector(press(_:))
        button.tip = ChannelWords.members
    }

    @objc private func press(_: Any?) {
        guard !picker.isOpen else { return picker.close() }
        picker.open(Self.items(members, adds: adds), from: button, withKeys: NSApp.currentEvent?.type == .keyDown, trailing: true) { [weak self] row in self?.chose(row) }
    }

    /// The row at `index` among the rows the list holds now chosen: Add People tells. The list is said again while it is open (someone
    /// joins, people can no longer be added), so where Add People stood when it opened says nothing.
    package func chose(_ index: Int) {
        let items = picker.list.items
        if items.indices.contains(index), items[index] == Self.addPeople { onAddPeople() }
    }

    /// Add People, the list's last row, apart under a divider.
    package static let addPeople = Picker.Item(MenuRow.Content(ChannelWords.addPeople, lead: .icon(.plus)), divided: true)

    /// The list's rows: each person under the people's eyebrow, then each agent under the agents', then, where it `adds`, Add
    /// People, apart.
    package static func items(_ members: ChannelMembers, adds: Bool = false) -> [Picker.Item] {
        let people = members.people.map { Picker.Item(MenuRow.Content($0.name, detail: $0.you ? ChannelWords.you : nil), head: ChannelWords.people) }
        let agents = members.agents.map { Picker.Item(MenuRow.Content($0), head: ChannelWords.agents) }
        return people + agents + (adds ? [addPeople] : [])
    }
}

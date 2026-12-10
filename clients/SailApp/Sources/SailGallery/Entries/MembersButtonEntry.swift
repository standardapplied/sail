import AppKit
import SailAPI
import SailControls
import SailLook

/// A channel's members button: at rest, under the pointer, pressed, and open over its list, the
/// list drawn as its floating box draws it, hung under the button, its trailing edge on the
/// button's.
@MainActor
extension GalleryEntry {
    static let membersButton = GalleryEntry(name: "members-button", title: "Members button", columns: 3, specimens: membersButtons)

    /// The members of `#app` as the wire lists them: people, one who left, and agents, one for its
    /// person and one the channel offers anyone.
    static let channelMembers: [Member] = [
        Member(channelID: "app", kind: .known(.person), id: "grace", name: "Grace", left: false),
        Member(channelID: "app", kind: .known(.person), id: "maxi", name: name("maxi"), left: false),
        Member(channelID: "app", kind: .known(.person), id: "ada", name: "Ada", left: false),
        Member(channelID: "app", kind: .known(.person), id: "bo", name: "Bo", left: true),
        Member(channelID: "app", kind: .known(.agent), id: "claude-code", name: "Claude", left: false, forPerson: "ada", harness: .known(.claudeCode)),
        Member(channelID: "app", kind: .known(.agent), id: "codex", name: "Codex", left: false, harness: .known(.codex)),
    ]

    static var everyone: ChannelMembers {
        ChannelMembers(channelMembers, me: me, name: name)
    }

    static var justYou: ChannelMembers {
        ChannelMembers(channelMembers.filter { $0.id == me }, me: me, name: name)
    }

    static func membersButtons(look: Look, mono: LabelFont) -> [Specimen] {
        [
            members("rest", everyone, look: look, mono: mono),
            members("hover", everyone, look: look, mono: mono) { Hover.put(over: $0, true) },
            members("pressed", everyone, look: look, mono: mono) {
                Hover.put(over: $0, true)
                $0.highlight(true)
            },
            members("focus", everyone, look: look, mono: mono) { $0.holdsKeys = true },
            members("open", everyone, look: look, mono: mono, open: .leftToRight),
            members("open, just you", justYou, look: look, mono: mono, open: .leftToRight),
            members("open, right to left", everyone, look: look, mono: mono, open: .rightToLeft),
        ]
    }

    /// The button alone, put in its state by `put`; or `open` in a direction, held down over its list.
    static func members(
        _ label: String, _ members: ChannelMembers, look: Look, mono: LabelFont, open: NSUserInterfaceLayoutDirection? = nil,
        put: @escaping @MainActor (SailButton) -> Void = { _ in }
    ) -> Specimen {
        let button = MembersButton(members, look: look, mono: mono).button
        let size = button.intrinsicContentSize, frame = button.frame(forAlignmentRect: NSRect(origin: .zero, size: size))
        guard let open else {
            button.frame = NSRect(origin: .zero, size: frame.size)
            put(button)
            return Specimen(label: label, view: button, size: frame.size)
        }
        let rightToLeft = open == .rightToLeft
        button.held = true
        let list = PickerList(look: look, mono: mono)
        list.show(MembersButton.items(members), highlightingOne: false)
        let box = Picker.size(of: list), room = Popover.room
        let ground = Ground(look: look, frame: NSRect(x: 0, y: 0, width: Double(box.width) + 2 * room, height: Double(size.height) + Picker.gap + Double(box.height) + room))
        let end = rightToLeft ? room : room + Double(box.width) - Double(size.width)
        button.frame = button.frame(forAlignmentRect: NSRect(x: end, y: 0, width: Double(size.width), height: Double(size.height)))
        let floating = PopBox(look: look)
        floating.frame = NSRect(x: room, y: Double(size.height) + Picker.gap, width: Double(box.width), height: Double(box.height))
        floating.inside.addSubview(list)
        list.frame = floating.bounds.insetBy(dx: Popover.padding, dy: Popover.padding)
        ground.addSubview(floating)
        ground.addSubview(button)
        return Specimen(label: label, view: ground, size: ground.frame.size, rightToLeft: rightToLeft)
    }
}

import AppKit
import Foundation
import SailControls
import SailShell
import SailLook

/// The gallery's components, one entry each: a new component is one more entry here.
@MainActor
extension GalleryEntry {
    static let all: [GalleryEntry] = [threadRow, boardCard, board, boardMenus, askCard, channelRow, newChannel, addPeople, threadComputer, threadFiles, messageRow, markdownPreview, lineIcons, statusGlyphs, family, environment, templateCard, buildCard, templateEdit, changeEnvironment]

    /// The instant every specimen's times are said from.
    static let now = Date.distantFuture
    static let me = "ada"
    static let names = ["ada": "Ada", "grace": "Grace", "maxi": "Maximiliana Featherstonehaugh-Okonkwo of the Platform Reliability Guild"]
    static let wide = 440.0, narrow = 280.0
    static let headerThreeLeast = ChannelsView.least
    static let longChannel = "billing-and-invoicing-platform-reliability-and-on-call-rotation"
    static let threadWide = 640.0, threadNarrow = 380.0
    static let upload = "Fix the flaky upload test"

    static func name(_ id: String) -> String {
        names[id] ?? id
    }

    static func state(_ facts: ThreadState.Facts) -> ThreadState {
        ThreadState(facts, me: me, name: name)
    }

    /// `view` laid out right to left: a list makes its row's content again each time it fills the
    /// row, after the gallery has turned the views it holds around, and its row's actions with it,
    /// which are turned once the row stands.
    static func directed(_ view: NSView) -> NSView {
        Gallery.direct(view)
        return view
    }

    /// A list of one two-line row on the surface, `width` wide, put under the pointer, chosen, or
    /// chosen with the list holding the keys; its actions those of a thread's row, over its end.
    static func row(
        _ label: String, _ shows: TwoLineRow, look: Look, mono: LabelFont, actions: [SailList.Action]? = nil, pose: Pose = Pose()
    ) -> Specimen {
        let made = actions ?? [SailList.Action("Copy link", onRow: false) {}, SailList.Action("Mark as unread", onRow: false) {}]
        return listed(label, TwoLineRowCell.item(id: "row", shows, look: look, actions: made), style: .list, width: wide, look: look, mono: mono, pose: pose)
    }

    /// A list of `style` holding `item` alone on the surface, `width` wide where the pose gives
    /// none, its row put in the pose; its actions over the row's end.
    static func listed(_ label: String, _ item: SailList.Item, style: RowStyle, width: Double, look: Look, mono: LabelFont, pose: Pose) -> Specimen {
        let list = SailList(rowStyle: style, look: look, mono: mono)
        list.actionsOver = \.surface
        list.entries = [.item(pose.rightToLeft ? SailList.Item(id: item.id, name: item.name, voice: item.voice, content: directed(item.content), actions: item.actions) : item)]
        let size = NSSize(width: pose.width ?? width, height: Double(list.rect(ofRow: 0).maxY))
        list.frame = NSRect(origin: .zero, size: size)
        _ = list.rowView(atRow: 0, makeIfNecessary: true)
        return Specimen(label: label, view: list, size: size, rightToLeft: pose.rightToLeft) { window in
            if pose.keys { window.makeFirstResponder(list) }
            if pose.chosen { list.choose("row") }
            if pose.rightToLeft { Gallery.direct(list) }
            list.layoutSubtreeIfNeeded()
            if pose.hovered, let row = list.rowView(atRow: 0, makeIfNecessary: true) { Hover.put(over: row, true) }
        }
    }
}

/// How a specimen is shown: its width where it is not its kind's own, under the pointer, chosen,
/// with the keys, right to left.
struct Pose {
    var width: Double?
    var hovered = false
    var chosen = false
    var keys = false
    var rightToLeft = false
}

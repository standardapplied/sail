import AppKit
import Foundation
import SailControls
import SailKitTestSupport
import SailShell

extension Driver {
    /// The channels run's steps: the channels' stream written with recorded frames, and ended, as
    /// ``GoldenDesk`` serves it; what the Channels section says of its channels, its threads and its
    /// connection; a thread chosen and This Mac chosen by a click; and its columns at a size.
    func performChannels(_ step: Step) async -> (Bool, String)? {
        let view = shell.channels
        if let frames = step.streamFrames {
            guard let bytes = try? frames.map({ try $0.bytes() }) else { return (false, "a frame of \(frames.map(\.name)) is not recorded") }
            let written = await waitUntilAsync(step.seconds ?? 10) { await GoldenDesk.shared.write(bytes) }
            return (written, written ? "wrote \(frames.map(\.name).joined(separator: ", "))" : "no channels' stream was open to write \(frames.map(\.name))")
        }
        if step.streamEnds == true {
            await GoldenDesk.shared.endStream()
            return (true, "the channels' stream ended")
        }
        if let names = step.channelsSidebar {
            let said = { view.sidebar.rows.map { $0.row.unread ? "\($0.row.name), unread" : $0.row.name } }
            let says = await waitUntil(step.seconds ?? 10) { said() == names }
            return (says, "the sidebar says \(said()), chosen \(view.sidebar.list.chosen ?? "none"); \(names) wanted")
        }
        if let rows = step.threadsSay {
            let says = await waitUntil(step.seconds ?? 10) { view.threads.said == rows }
            return (says, "the threads say \(view.threads.said); \(rows) wanted")
        }
        if let word = step.channelHeaderSays {
            let said = { view.threads.header.map { $0.connection.said ?? "" } }
            let says = await waitUntil(step.seconds ?? 10) { said() == word }
            return (says, "the header says \(said().map { "“\($0)”" } ?? "nothing, as there is none"); “\(word)” wanted")
        }
        if let title = step.chooseThread {
            let list = view.threads.list
            let id = { list.entries.lazy.compactMap { entry -> String? in if case let .item(item) = entry, item.name == title { item.id } else { nil } }.first }
            guard await waitUntil(step.seconds ?? 10, { id() != nil }), let row = id(), await clickRow(row, in: list) else { return (false, "no thread row says \(title): \(view.threads.said)") }
            return (true, "clicked \(title); chosen \(list.chosen ?? "none")")
        }
        if let name = step.chooseChannel {
            let list = view.sidebar.list
            let id = { view.sidebar.rows.first { $0.row.name == name }?.id }
            guard await waitUntil(step.seconds ?? 10, { id() != nil }), let row = id(), await clickRow(row, in: list) else { return (false, "no channel row says \(name): \(view.sidebar.rows.map(\.row.name))") }
            let chosen = await waitUntil(step.seconds ?? 5) { view.chosen == row }
            return (chosen, "clicked \(name); the section shows \(view.chosen ?? "no channel")")
        }
        if let id = step.channelEmpty {
            do {
                try await GoldenDesk.shared.answerEmptyChannel(id)
                return (true, "channel \(id) holds no thread from now on")
            } catch {
                return (false, "the recorded pages: \(error)")
            }
        }
        if let title = step.hoverThread {
            let list = view.threads.list
            let id = list.entries.lazy.compactMap { entry -> String? in if case let .item(item) = entry, item.name == title { item.id } else { nil } }.first
            guard title.isEmpty || id != nil else { return (false, "no thread row says \(title)") }
            list.point(at: id)
            return (true, title.isEmpty ? "the pointer given back" : "the pointer over \(title)")
        }
        if step.chooseThisMac == true {
            guard await clickRow(ChannelsSidebar.thisMac, in: view.sidebar.list) else { return (false, "This Mac's row could not be clicked") }
            let shown = await waitUntil(step.seconds ?? 5) { self.shell.rail.selected == .sessions && view.isHidden }
            return (shown, "the rail shows \(shell.rail.selected?.rawValue ?? "nothing"); the sidebar's chosen row is \(view.sidebar.list.chosen ?? "none")")
        }
        if let asked = step.channelsAsked {
            let reached = await waitUntilAsync(step.seconds ?? 10) { await GoldenDesk.shared.counts(of: Array(asked.keys)) == asked }
            return (reached, "asked \(await GoldenDesk.shared.counts(of: Array(asked.keys))); \(asked) wanted")
        }
        if let rightToLeft = step.channelsRightToLeft {
            Self.direct(view, rightToLeft: rightToLeft)
            view.changed([.me, .threads])
            view.layoutSubtreeIfNeeded()
            return (true, "the Channels section is laid out \(rightToLeft ? "right to left" : "left to right")")
        }
        if step.channelsFit == true {
            view.layoutSubtreeIfNeeded()
            let fault = channelsFault(view)
            return (fault == nil, fault ?? "the sidebar \(view.sidebar.frame), the threads \(view.threads.frame) and the room after them fit \(view.bounds)")
        }
        return nil
    }

    /// What does not fit in the Channels section now: the threads under their least width, a column
    /// past the section's edge or over another, or the header's controls outside the threads'.
    private func channelsFault(_ view: ChannelsView) -> String? {
        let sidebar = view.sidebar.frame, threads = view.threads.frame, bounds = view.bounds
        guard Double(threads.width) >= ChannelsView.threadsWidth.least - 0.5 else { return "the threads are \(threads.width) pt wide, under their least" }
        guard bounds.contains(sidebar), bounds.contains(threads), sidebar.intersection(threads).width < 0.5 else {
            return "the sidebar \(sidebar) and the threads \(threads) do not stand side by side in \(bounds)"
        }
        guard let header = view.threads.header else { return nil }
        let controls = [header.members.button as NSView, header.newThread].map { $0.convert($0.bounds, to: view.threads) }
        guard controls.allSatisfy({ view.threads.bounds.insetBy(dx: -0.5, dy: -0.5).contains($0) }) else { return "the header's controls \(controls) leave the threads \(view.threads.bounds)" }
        return nil
    }
}

extension Step {
    /// A recorded frame of the channels' stream, `stream-<name>.json`, its `id` and the `event` of
    /// the message it carries given anew, that message's `seq`, and any of its object's fields, where
    /// these are set.
    struct StreamFrame: Decodable {
        var name: String
        var id: Int?
        var seq: Int?
        /// Fields of the object it carries given anew, as another channel's added.
        var object: [String: String]?

        func bytes() throws -> [UInt8] {
            try Wire.frame(name, id: id) { data in
                guard var object = data["object"] as? [String: Any] else { return }
                if let id, object["event"] != nil { object["event"] = id }
                if let seq { object["seq"] = seq }
                for (key, value) in self.object ?? [:] { object[key] = value }
                data["object"] = object
            }
        }
    }
}

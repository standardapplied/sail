import Foundation
import SailFiles

/// What a chat's box holds to send with its next message: a chip for each file, folder or image
/// dropped or pasted on the chat, uploaded at once into the chat's own drops folder in its
/// workspace. Each chip is a drop of its own, so it has its own progress and its own refusal, and
/// they run one at a time in the order added, as a workspace takes one drop at a time. Nothing is
/// sent until the message is: a chip removed before then takes its file with it.
@MainActor
public final class ChatAttachments {
    public struct Chip: Identifiable, Equatable, Sendable {
        public enum State: Equatable, Sendable {
            /// On its way, or waiting for the ones before it: how much the runner holds, 0 to 1.
            case uploading(fraction: Double)
            /// In the workspace, stored at `path`, as the runner named it.
            case landed(path: String)
            /// Not uploaded, in words; `again` where sending it again may land it.
            case refused(String, again: Bool)
        }

        public let id: Int
        /// Its name on this device, as the person knows it.
        public let name: String
        public let size: Int64
        /// Where it is on this device, for an image's thumbnail.
        public let source: String
        public internal(set) var state: State
        var request: DropRequest

        var uploading: Bool {
            if case .uploading = state { true } else { false }
        }

        var path: String? {
            if case let .landed(path) = state { path } else { nil }
        }
    }

    /// The most files one message takes, and the most bytes: the server's own bound on the first.
    public nonisolated static let most = 20
    public nonisolated static let mostBytes: Int64 = 256 << 20

    public private(set) var chips: [Chip] = []
    /// A chip was added, moved on or left.
    public var onChange: @MainActor () -> Void = {}

    private let start: @MainActor (DropRequest) -> FileDrop
    private let delete: @MainActor (String) -> Void
    private var running: (chip: Int, drop: FileDrop)?
    private var numbered = 0
    /// How often each chip was numbered again, and the chips a send that failed gave back.
    private var renumbered: [Int: Int] = [:]
    private var offered: Set<Int> = []
    private var settling: [CheckedContinuation<Void, Never>] = []
    /// The chat's pane is gone: nothing is uploaded or sent for it any more.
    private(set) var gone = false

    /// `start` makes the drop of one chip; `delete` removes the file stored at a path of the
    /// workspace, for a chip removed after it landed.
    public init(start: @escaping @MainActor (DropRequest) -> FileDrop, delete: @escaping @MainActor (String) -> Void) {
        self.start = start
        self.delete = delete
    }

    /// Whether a chip is still on its way: Send waits for it.
    public var uploading: Bool {
        chips.contains(where: \.uploading)
    }

    /// Whether a chip was not uploaded: Send sends nothing until it is removed or sent again.
    public var refused: Bool {
        chips.contains { if case .refused = $0.state { true } else { false } }
    }

    /// Adds a chip for each of `sources` and uploads them to chat `chat` of `workspace`, numbered
    /// on from the most this box or the chat's log (`logged`) numbered before, so two items of one
    /// name both land. Over the limits with what the box holds already, the whole of it is refused
    /// in the words returned and nothing is uploaded.
    func add(_ sources: [String], to chat: String, workspace: String, project: String, logged: Int) async -> String? {
        let first = max(numbered, logged)
        numbered = first + sources.count
        let requests = sources.enumerated().map { DropRequest.session(project: project, workspace: workspace, session: chat, sources: [$0.element], taken: first + $0.offset) }
        let sizes = await Self.sizes(requests)
        guard !gone else { return nil }
        guard chips.count + requests.count <= Self.most else { return ChatWords.tooManyFiles }
        guard chips.reduce(0, { $0 + $1.size }) + sizes.reduce(0, +) <= Self.mostBytes else {
            return zip(requests, sizes).first { $0.1 > Self.mostBytes }.map { ChatWords.tooLarge($0.0.own[0], $0.1) } ?? ChatWords.tooMuch
        }
        chips += zip(requests, sizes).map { request, size in
            Chip(id: Self.number(request), name: request.own[0], size: size, source: request.sources[0], state: .uploading(fraction: 0), request: request)
        }
        next()
        changed()
        return nil
    }

    /// Walks the sources off the main actor: a folder is as large as all it holds.
    private nonisolated static func sizes(_ requests: [DropRequest]) async -> [Int64] {
        requests.map { $0.sizes()[0] }
    }

    /// The number a chip's upload is named by, which is the chip's too.
    private static func number(_ request: DropRequest) -> Int {
        ChatWords.number(request.names[0].shown) ?? 0
    }

    /// Removes chip `id`: its upload is stopped, or its file deleted where it landed.
    public func remove(_ id: Int) {
        guard let at = chips.firstIndex(where: { $0.id == id }) else { return }
        let chip = chips.remove(at: at)
        if let path = chip.path { delete(path) }
        if running?.chip == id { running?.drop.cancel() }
        changed()
    }

    /// Sends chip `id` again, where its refusal offers that.
    public func tryAgain(_ id: Int) {
        guard let at = chips.firstIndex(where: { $0.id == id }), case .refused(_, again: true) = chips[at].state else { return }
        chips[at].state = .uploading(fraction: 0)
        next()
        changed()
    }

    /// The chat's pane is gone: the running upload is stopped, no other starts, and the files of
    /// the chips that landed and were never sent are deleted. Those a failed send gave back stay:
    /// the message may have been taken with them, and its unsent line sends their paths again.
    public func end() {
        gone = true
        onChange = {}
        chips.filter { !offered.contains($0.id) }.compactMap(\.path).forEach(delete)
        chips = []
        running?.drop.cancel()
        changed()
    }

    /// Returns once no chip is on its way.
    func settled() async {
        guard uploading else { return }
        await withCheckedContinuation { settling.append($0) }
    }

    /// The landed chips leave the box with the message they are sent with, as many as a message
    /// takes: those a failed send gave back may stand before as many added since.
    func take() -> [Chip] {
        let taken = Array(chips.filter { $0.path != nil }.prefix(Self.most))
        chips.removeAll { chip in taken.contains { $0.id == chip.id } }
        return taken
    }

    /// The chips of a message that was not sent are the box's again, before those added since.
    func giveBack(_ back: [Chip]) {
        guard !back.isEmpty, !gone else { return }
        offered.formUnion(back.map(\.id))
        chips.insert(contentsOf: back, at: 0)
        changed()
    }

    /// The files stored at `paths` went with a message after all: their chips leave, the files stay.
    func forget(_ paths: [String]) {
        guard chips.contains(where: { $0.path.map(paths.contains) ?? false }) else { return }
        chips.removeAll { $0.path.map(paths.contains) ?? false }
        changed()
    }

    private func changed() {
        if !uploading {
            settling.forEach { $0.resume() }
            settling = []
        }
        onChange()
    }

    private func next() {
        guard running == nil, let chip = chips.first(where: \.uploading) else { return }
        let drop = start(chip.request)
        running = (chip.id, drop)
        Task {
            async let outcome = drop.run()
            for await progress in drop.progress {
                guard let at = chips.firstIndex(where: { $0.id == chip.id }) else { continue }
                chips[at].state = .uploading(fraction: progress.fraction)
                onChange()
            }
            ended(chip, await outcome)
        }
    }

    /// The upload of `chip` ended as `outcome`. One removed meanwhile that landed all the same (a
    /// drop already landing lands) has its file deleted. One that landed under another name than
    /// it was sent under (the folder held that name already: a file an earlier box left unsent)
    /// is not an attachment the server takes: that file is deleted and the chip uploaded again
    /// under the next number.
    private func ended(_ chip: Chip, _ outcome: FileDrop.Outcome) {
        running = nil
        let state = Self.state(outcome, of: chip.request)
        let landed: String? = if case let .landed(path)? = state { path } else { nil }
        if let at = chips.firstIndex(where: { $0.id == chip.id }) {
            if let landed, landed != chip.request.stored(chip.request.names)?.first {
                delete(landed)
                chips[at] = numberedOn(chips[at])
            } else if let state {
                chips[at].state = state
            } else {
                chips.remove(at: at)
            }
        } else if let landed {
            delete(landed)
        }
        if !gone { next() }
        changed()
    }

    /// `chip` to upload again under the next number; refused, with Try Again, once it was
    /// numbered again as often as a box holds chips, so a runner that never lands a name as sent
    /// is not uploaded to for ever.
    private func numberedOn(_ chip: Chip) -> Chip {
        var chip = chip
        let times = (renumbered[chip.id] ?? 0) + 1
        guard times < Self.most else {
            renumbered[chip.id] = nil
            chip.state = .refused(ChatWords.nothingUploaded, again: true)
            return chip
        }
        renumbered[chip.id] = times
        chip.request = chip.request.numbered(after: numbered)
        numbered += 1
        chip.state = .uploading(fraction: 0)
        return chip
    }

    /// What a chip says once its upload ended as `outcome`; nil for one stopped, which says nothing.
    private static func state(_ outcome: FileDrop.Outcome, of request: DropRequest) -> Chip.State? {
        switch outcome {
        case let .landed(names, _), let .unflushed(names, _, _):
            request.stored(names)?.first.map { .landed(path: $0) } ?? .refused(ChatWords.nothingUploaded, again: false)
        case let .refused(.known(.tooLarge), message), let .unsure(_, _, message):
            .refused(message, again: false)
        case let .refused(_, message), let .failed(message), let .partly(_, _, _, message):
            .refused(message, again: true)
        case .lost:
            .refused(DropSaid.lost(request).sentence, again: true)
        case .cancelled:
            nil
        }
    }
}

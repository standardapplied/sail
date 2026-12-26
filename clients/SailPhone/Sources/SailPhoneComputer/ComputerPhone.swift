import Foundation
import SailAPI
import SailPanels
import SailPhoneSession
import SailPhoneShell
import SailTerminalWire
import SwiftUI
import UIKit

/// What a thread's computer's page asks of the person's terminals, by closure, so the page knows nothing of the Terminals hub: how many
/// of the thread's terminals are open (nil where the list is not read), whether one is being opened in it, why the last open failed,
/// and Open terminal, which shows the terminal once it is held.
public struct ComputerTerminals {
    public var count: @MainActor (_ thread: String) -> Int?
    public var opening: @MainActor (_ thread: String) -> Bool
    public var failure: @MainActor () -> String?
    public var open: @MainActor (_ thread: String, _ shown: @escaping @MainActor (_ terminal: String) -> Void) -> Void
    /// Shows the person's terminals, grouped by thread.
    public var list: @MainActor () -> Void

    public init(
        count: @escaping @MainActor (String) -> Int? = { _ in nil }, opening: @escaping @MainActor (String) -> Bool = { _ in false },
        failure: @escaping @MainActor () -> String? = { nil }, open: @escaping @MainActor (String, @escaping @MainActor (String) -> Void) -> Void = { _, _ in },
        list: @escaping @MainActor () -> Void = {}
    ) {
        self.count = count
        self.opening = opening
        self.failure = failure
        self.open = open
        self.list = list
    }
}

/// What the one who composes the app asks the computer's pages to open with: nothing, for the app itself.
public struct ComputerLaunch: Equatable, Sendable {
    /// The computer's page opens with Delete computer's sheet up.
    public var deleting = false
    /// Files' Find opens with these words typed.
    public var find: String?

    public init(deleting: Bool = false, find: String? = nil) {
        self.deleting = deleting
        self.find = find
    }
}

/// A thread's computer and its files on the phone: the computer's page, pushed over the thread from its More menu or its activity
/// sheet; Files, pushed from it; a folder over Files; a file's reader over either. Every page of one thread's files shares one visit
/// (``ThreadFilesHub``).
public enum ComputerPhone {
    @MainActor
    public static func install(
        into destinations: inout LiveScreens.Destinations, terminals: ComputerTerminals, files: ThreadFilesHub, launch: ComputerLaunch = ComputerLaunch()
    ) {
        destinations.computer = { thread, context in
            AnyView(ComputerScreen(session: context.session, thread: thread, terminals: terminals, deleting: launch.deleting))
        }
        destinations.threadFiles = { thread, folder, context in
            AnyView(FilesScreen(session: context.session, thread: thread, folder: folder.map(FileKey.name), hub: files, find: folder == nil ? launch.find : nil))
        }
        destinations.threadFile = { thread, path, context in
            AnyView(FileReaderScreen(session: context.session, thread: thread, path: FileKey.name(path), hub: files))
        }
    }
}

/// Each thread's one visit to its files while any place shows them (WIRE.md 4k, section 5): made and opened as the first page of them
/// shows, shared by every page over it, and closed once none of the shell's paths holds a page of them and nothing else holds them
/// (``hold(_:)``), so leaving the thread ends its connection and coming back opens one again. The app leaving the front ends every
/// connection, as iOS would; coming back opens them again, what they held drawn meanwhile.
@MainActor
public final class ThreadFilesHub {
    private let door: any ThreadFilesDoor
    private let shell: PhoneShellModel
    private var visits: [String: ThreadFilesVisit] = [:]
    private var holds: [String: Int] = [:]
    private var watches: [any NSObjectProtocol] = []

    /// `door` opens each thread's files connection; `shell` says which pages are on screen. Made once a launch, it first removes what
    /// a reader of an earlier launch kept (``FileRead/sweepFiles()``).
    public init(door: any ThreadFilesDoor, shell: PhoneShellModel) {
        FileRead.sweepFiles()
        self.door = door
        self.shell = shell
        let centre = NotificationCenter.default
        watches.append(centre.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.appLeftTheFront() }
        })
        watches.append(centre.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.appCameBack() }
        })
    }

    /// Thread `thread`'s visit, made and opened where none is.
    public func visit(_ thread: String) -> ThreadFilesVisit {
        if let held = visits[thread] { return held }
        let made = ThreadFilesVisit(thread: thread, door: door)
        visits[thread] = made
        made.start()
        return made
    }

    /// Holds thread `thread`'s visit open for something other than its pages (the composer's `@` list finding its files): until it is
    /// let go (``letGo(_:)``), it is not closed when its pages go.
    public func hold(_ thread: String) -> ThreadFilesVisit {
        holds[thread, default: 0] += 1
        return visit(thread)
    }

    /// Lets go of a hold of thread `thread`'s visit: closed once nothing holds it and no page of it shows.
    public func letGo(_ thread: String) {
        let left = (holds[thread] ?? 1) - 1
        holds[thread] = left > 0 ? left : nil
        leave(thread)
    }

    /// A page of thread `thread`'s files went: its visit is closed once the shell holds no page of them and nothing else holds it.
    public func leave(_ thread: String) {
        guard holds[thread] == nil, !shows(thread), let visit = visits.removeValue(forKey: thread) else { return }
        visit.close()
    }

    /// Whether any tab's path holds a page of thread `thread`'s files.
    func shows(_ thread: String) -> Bool {
        PhoneTab.allCases.contains { tab in
            shell.path(of: tab).contains { page in
                switch page {
                case let .threadFiles(held, _), let .threadFile(held, _): held == thread
                default: false
                }
            }
        }
    }

    private func appLeftTheFront() {
        for visit in visits.values { visit.suspend() }
    }

    private func appCameBack() {
        for visit in visits.values { visit.resume() }
    }
}

/// A file's path as a destination names it (its ``FileName/key``) and back: the path itself while it is UTF-8, else its bytes in hex
/// after a NUL.
enum FileKey {
    static func name(_ key: String) -> FileName {
        guard key.hasPrefix("\u{0}") else { return FileName(key) }
        let hex = Array(key.utf8.dropFirst())
        var bytes: [UInt8] = []
        var index = 0
        while index + 1 < hex.count {
            let pair = String(decoding: hex[index ... index + 1], as: UTF8.self)
            if let byte = UInt8(pair, radix: 16) { bytes.append(byte) }
            index += 2
        }
        return FileName(bytes)
    }
}

import SailAPI
import SailDesign
import SailFiles
import SailPanels
import SailPhoneChannels
import SailPhoneSession
import SailPhoneShell
import SailSession
import SailTerminalWire
import SailTouchLook
import SwiftUI
import UIKit

/// One file of a thread's computer, read whole over the visit's connection (``FileRead``) and shown in the artifacts' reader: text in
/// the code face, a row at a time (``TextFileView``); an image drawn to the page's width; anything else said with its size, with
/// Share. Skeleton lines of the reader's shape while it is read; a file too large, refused or cut off said in words, with Try again
/// where asking again may mend it. Share in the bar once the bytes are here. Read-only.
struct FileReaderScreen: View {
    let session: PhoneSession
    let thread: String
    let path: FileName
    let hub: ThreadFilesHub
    @State private var visit: ThreadFilesVisit?
    @State private var read: FileRead?
    @State private var arrived = false
    @Environment(\.look) private var look
    @Environment(\.threadIsOnTop) private var onTop

    var body: some View {
        Group {
            if let read {
                content(read)
            } else {
                reading
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color(look.surface).ignoresSafeArea())
        .pageHead(path.leaf.shown, thread: folder)
        .toolbar {
            if let file = read?.file {
                ToolbarItem(placement: .topBarTrailing) {
                    ShareLink(item: file) { BarSymbol.share.image }
                        .tip(FileReaderWords.share)
                        .accessibilityIdentifier("file-share")
                }
            }
        }
        .onAppear { visit = visit ?? hub.visit(thread) }
        // Opened where the store holds no such thread (a launch straight to this page): the thread under it would have.
        .onChange(of: onTop, initial: true) { _, top in
            if top, session.store.held(thread: thread) == nil { session.store.open(thread: thread) }
        }
        .onChange(of: visit?.connection == .open, initial: true) { _, open in
            if open { readIfNeeded() }
        }
        .onDisappear {
            if let read, let visit { visit.letGo(read) }
            hub.leave(thread)
        }
        .accessibilityIdentifier("file-reader")
    }

    /// The folder holding the file under the computer's, as the bar says it under its name.
    private var folder: String? {
        let root = FileName(FileTree.workspaceHome + "/workspace")
        guard let holder = path.holder else { return nil }
        if holder == root { return FilesWords.title }
        guard holder.isUnder(root) else { return holder.shown }
        return String(decoding: holder.bytes.dropFirst(root.slashed.count), as: UTF8.self)
    }

    /// Reads it once the connection is open: the first time, and again where the last read was cut off with the connection.
    private func readIfNeeded() {
        guard let visit else { return }
        if let read, case .ended = read.state {} else if read != nil { return }
        read = visit.read(path)
    }

    private var reading: some View {
        TouchLoader(Array(repeating: .list(level: 0, glyph: false), count: 5), waitsOn: FilesWords.waitingOn, said: FileReaderWords.reading) { arrived = true }
            .padding(.horizontal, Look.Space.xl)
            .padding(.top, Look.Space.l)
    }

    @ViewBuilder
    private func content(_ read: FileRead) -> some View {
        switch read.state {
        case .reading: reading
        case let .text(file): TextFileView(file: file).transition(TouchLoader.arrival(arrived))
        case let .image(file): ImageFile(file: file).transition(TouchLoader.arrival(arrived))
        case let .notText(words, file): Said(words: words, file: file, again: nil)
        case let .tooLarge(words): Said(words: words, file: nil, again: nil)
        case let .refused(words): Said(words: words, file: nil, again: nil)
        case let .ended(words): Said(words: words, file: nil, again: visit?.connection == .open ? { self.read = visit?.read(path) } : nil)
        }
    }
}

/// An image of the computer's, drawn to the page's width, scrolled where it is taller.
private struct ImageFile: View {
    let file: URL
    @State private var image: UIImage?

    var body: some View {
        ScrollView {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity)
                    .padding(Look.Space.l)
                    .accessibilityLabel(file.lastPathComponent)
            }
        }
        .task(id: file) {
            let file = file
            image = await Task.detached(priority: .userInitiated) { UIImage(contentsOfFile: file.path) }.value
        }
    }
}

/// A file with nothing to draw but what is said of it: why, Share where its bytes are here, Try again where asking again may mend it.
private struct Said: View {
    let words: String
    let file: URL?
    let again: (() -> Void)?
    @Environment(\.look) private var look

    var body: some View {
        VStack(spacing: Look.Space.m) {
            Image(systemName: Symbol.document.rawValue)
                .sailSymbol(.hero)
                .foregroundStyle(Color(look.textTertiary))
                .accessibilityHidden(true)
            Text(words)
                .sailText(.body)
                .foregroundStyle(Color(look.textSecondary))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("file-said")
            if let file {
                ShareLink(item: file) { Text(FileReaderWords.share) }
                    .buttonStyle(CardButtonStyle(kind: .secondary, look: look, outlined: true))
                    .fixedSize()
            }
            if let again {
                Button(SailAPI.Said.tryAgain, action: again)
                    .buttonStyle(CardButtonStyle(kind: .secondary, look: look, outlined: true))
                    .fixedSize()
            }
        }
        .padding(Look.Space.xxl)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

enum FileReaderWords {
    static let share = "Share", reading = "Reading the file"
}

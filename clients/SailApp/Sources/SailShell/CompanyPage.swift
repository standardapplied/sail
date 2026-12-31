import Foundation
import Observation
import SailAPI
import SailControls
import SailDesign
import SailLook
import SailPanels
import SwiftUI

/// Configure ▸ Company (DESIGN-SYSTEM.md section 4): the company's name and its logo, an admin's to change. The name is renamed in
/// place and sent (`PATCH /v1/server`), the name sent shown, dimmed, while it is on its way; the logo is a file the person picks,
/// made the square PNG the server takes before anything is sent (``LogoImage``), then set (`PUT /v1/server/logo`), or removed
/// (`DELETE /v1/server/logo`). Every write goes through the company's one path (``CompanyServer``), whose answer the rail's tile,
/// Home's title and this page then say; a refusal, the server's or the app's, is said under its row. The company's people are read
/// apart (``ConfigurePages/people``), and listed under them.
@Observable
@MainActor
package final class CompanyPageModel {
    /// A write of the logo under way.
    package enum LogoWrite: Equatable, Sendable {
        case setting, removing
    }

    /// The name is being typed over where it stands.
    package private(set) var renaming = false
    /// The name sent, until the server answers it.
    package private(set) var naming: String?
    /// Why the last naming was refused.
    package private(set) var nameRefused: String?
    /// The write of the logo under way.
    package private(set) var logoWrite: LogoWrite?
    /// Why the last logo picked or sent was refused.
    package private(set) var logoRefused: String?
    /// The file picker is up for the logo.
    package var choosingFile = false

    /// The last naming and the last write of the logo, what a test awaits.
    @ObservationIgnored package private(set) var nameSent: Task<Void, Never>?
    @ObservationIgnored package private(set) var logoSent: Task<Void, Never>?
    @ObservationIgnored private let server: CompanyServer

    package init(server: CompanyServer) {
        self.server = server
    }

    /// Rename, or Name this company: the name typed over where it stands, while no write of the company is on its way (one at a time,
    /// so no answer older than another stands over it).
    package func beginRename() {
        guard naming == nil, logoWrite == nil else { return }
        nameRefused = nil
        renaming = true
    }

    /// The name typed kept (Return, or the keys going elsewhere) and sent, trimmed; Escape (nil), nothing typed, the name it has, or
    /// a field that ends once its renaming no longer stands (another person signed in meanwhile) sends nothing.
    package func rename(_ typed: String?) {
        guard renaming else { return }
        renaming = false
        let name = typed?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let company = server.company
        guard !name.isEmpty, !(company.named && name == company.name) else { return }
        naming = name
        nameRefused = nil
        nameSent = Task { [weak self, server] in
            let refusal = await Self.refusal { () throws(SailError) in try await server.write(try Endpoint.nameServer(name)) }
            guard let self, !Task.isCancelled else { return }
            naming = nil
            nameRefused = refusal
        }
    }

    /// Choose image: the file picker up.
    package func chooseLogo() {
        guard logoWrite == nil, naming == nil else { return }
        logoRefused = nil
        choosingFile = true
    }

    /// The file the picker gave, read and set as the logo; a file it gave that cannot be read is said, and the picker cancelled
    /// says nothing.
    package func chose(_ picked: Result<URL, any Error>) {
        guard case let .success(url) = picked else { return }
        make { LogoImage.squarePNG(at: url) }
    }

    /// `data` made the logo the server takes and sent, or why it cannot be one said and nothing sent.
    package func setLogo(_ data: Data) {
        make { LogoImage.squarePNG(data) }
    }

    /// The logo made by `logo` off the main actor (a file read, an image decoded and drawn again as a PNG, which no view waits
    /// on: DESIGN-SYSTEM.md section 3.7, "snappiness") and sent, the write standing as under way from the press; or why it cannot
    /// be one said and nothing sent. Nothing while a write of the company is on its way.
    private func make(_ logo: @escaping @Sendable () -> Result<Data, LogoImage.Refusal>) {
        guard logoWrite == nil, naming == nil else { return }
        logoWrite = .setting
        logoRefused = nil
        logoSent = Task { [weak self, server] in
            let refusal: String?
            switch await Task.detached(priority: .userInitiated, operation: logo).value {
            case let .failure(why): refusal = why.said
            case let .success(png):
                guard !Task.isCancelled else { return }
                refusal = await Self.refusal { () throws(SailError) in try await server.write(.setServerLogo(png)) }
            }
            guard let self, !Task.isCancelled else { return }
            logoWrite = nil
            logoRefused = refusal
        }
    }

    /// Remove: the logo cleared, the rail's tile its monogram again.
    package func removeLogo() {
        guard logoWrite == nil, naming == nil else { return }
        write(.removeServerLogo, as: .removing)
    }

    /// Another person signed in, or none: nothing under way or said of the last one's.
    func forget() {
        nameSent?.cancel()
        logoSent?.cancel()
        (nameSent, logoSent) = (nil, nil)
        renaming = false
        naming = nil
        nameRefused = nil
        logoWrite = nil
        logoRefused = nil
        choosingFile = false
    }

    private func write(_ endpoint: Endpoint<Me.Server>, as kind: LogoWrite) {
        logoWrite = kind
        logoRefused = nil
        logoSent = Task { [weak self, server] in
            let refusal = await Self.refusal { () throws(SailError) in try await server.write(endpoint) }
            guard let self, !Task.isCancelled else { return }
            logoWrite = nil
            logoRefused = refusal
        }
    }

    /// What `write` was refused for, in the server's words; nil where it was taken.
    private static func refusal(_ write: () async throws(SailError) -> Void) async -> String? {
        do throws(SailError) {
            try await write()
            return nil
        } catch {
            return error.description
        }
    }
}

/// Configure ▸ Company's page: the Name and Logo sections, each a row with what an admin may do at its end, and its refusal under
/// it, everyone else reading them; then the company's people, read-only.
struct CompanyPageView: View {
    let shell: ShellModel
    @Bindable var model: CompanyPageModel
    let people: ConfigureRead<People>

    var body: some View {
        PageFrame(FoundationWords.company) {
            PageSection(CompanyWords.name, note: shell.admin ? nil : CompanyWords.adminsChange) {
                CompanyNameRow(shell: shell, model: model)
            }
            PageSection(CompanyWords.logo, note: shell.admin ? CompanyWords.logoNote : nil) {
                CompanyLogoRow(shell: shell, model: model)
            }
            PeopleSection(read: people)
        }
        .fileImporter(isPresented: $model.choosingFile, allowedContentTypes: [.image]) { model.chose($0) }
    }
}

/// The company's people under People, each by name with their handle and role; a skeleton of them while they are read, the notice
/// that there are none or why they could not be read, with Try again where asking again may mend it; a later read's failure said
/// over the rows.
struct PeopleSection: View {
    let read: ConfigureRead<People>
    /// The skeleton of this read showed, so what takes its place fades in.
    @State private var arrived = false

    var body: some View {
        let title = ConfigureWords.people
        switch read.shows {
        case .reading:
            PageSection(title) {
                Kit.Loader(Self.reading, waitsOn: PanelWords.waitingForServer, said: PanelWords.loading, identifier: ShellIDs.configureLoader(.company)) { arrived = true }
                    .onDisappear { DispatchQueue.main.async { arrived = false } }
            }
        case let .failed(error):
            PageNotice(title: ConfigureWords.cannotRead(title), words: error.description, failed: true, action: Self.again(error), press: read.read)
                .transition(Kit.arrival(arrived))
        case let .read(body, failed):
            if let failed {
                Kit.Banner(.error, title: ConfigureWords.cannotRead(title), sentence: failed.description) {
                    if let again = Self.again(failed) { Kit.Button(again, size: .small, action: read.read) }
                }
                .accessibilityIdentifier(ShellIDs.configureNote(.company))
            }
            let listed = Self.rows(body)
            if listed.isEmpty {
                PageNotice(title: ConfigureWords.noPeople.title, words: ConfigureWords.noPeople.words).transition(Kit.arrival(arrived))
            } else {
                PageSection(title) {
                    PageList(listed) { ShellIDs.configureRow(.company, $0) }.transition(Kit.arrival(arrived))
                }
            }
        }
    }

    /// The people being read: three of their rows under People.
    static var reading: [SkeletonRow] {
        Array(repeating: .page(glyph: false), count: 3)
    }

    /// Try again, where asking again may mend what failed.
    private static func again(_ error: SailError) -> String? {
        error.mayTryAgain ? Said.tryAgain : nil
    }

    /// A person of the company: their name, their handle, and their role as one capitalised word (``ConfigureWords/role(_:)``), one
    /// the app does not know of too.
    static func rows(_ body: People) -> [PageRowFacts] {
        body.people.map { person in
            let role = switch person.role {
            case let .known(role): role.rawValue
            case let .unknown(word): word
            }
            return PageRowFacts(id: person.id, title: person.name, detail: person.handle, note: ConfigureWords.role(role))
        }
    }
}

/// The company's name, or the field it is typed in; the name sent, dimmed, while it is on its way; Rename, or Name this company, at
/// its end for an admin.
private struct CompanyNameRow: View {
    let shell: ShellModel
    let model: CompanyPageModel
    @Environment(\.look) private var look

    var body: some View {
        let company = shell.company
        PageRowFrame(failed: model.nameRefused.map { FieldProblem($0) }) {
            if model.renaming {
                Kit.RenameField(company.named ? company.name : "") { model.rename($0) }
                    .accessibilityIdentifier(ShellIDs.companyNameField)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    Text(model.naming ?? company.name)
                        .font(.interface(.label))
                        .foregroundStyle(Color(look.text))
                        .opacity(model.naming == nil ? 1 : Look.dim)
                    Text(company.named ? CompanyWords.named : CompanyWords.unnamed)
                        .font(.interface(.small))
                        .foregroundStyle(Color(look.textSecondary))
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(model.naming ?? company.name)
                .accessibilityValue(company.named ? CompanyWords.named : CompanyWords.unnamed)
                .accessibilityIdentifier(ShellIDs.companyName)
            }
        } trailing: {
            if shell.admin, !model.renaming {
                Kit.Button(model.naming != nil ? CompanyWords.naming : company.named ? CompanyWords.rename : CompanyWords.nameCompany, size: .small, busy: model.naming != nil) {
                    model.beginRename()
                }
                .disabled(model.naming != nil || model.logoWrite != nil)
                .accessibilityIdentifier(ShellIDs.companyRename)
            }
        }
    }
}

/// The company's face as the rail's tile shows it, what it is, and, for an admin, Choose image and, while a logo is set, Remove.
private struct CompanyLogoRow: View {
    let shell: ShellModel
    let model: CompanyPageModel
    @Environment(\.look) private var look

    var body: some View {
        PageRowFrame(failed: model.logoRefused.map { FieldProblem($0) }) {
            HStack(spacing: Look.Space.m) {
                CompanyFace(company: shell.company, logo: shell.logo)
                Text(shell.logoSet ? CompanyWords.logoSet : CompanyWords.monogram)
                    .font(.interface(.label))
                    .foregroundStyle(Color(look.text))
            }
        } trailing: {
            if shell.admin {
                HStack(spacing: Look.Space.s) {
                    if shell.logoSet {
                        Kit.Button(model.logoWrite == .removing ? CompanyWords.removing : CompanyWords.remove, kind: .destructive, size: .small, busy: model.logoWrite == .removing) {
                            model.removeLogo()
                        }
                        .accessibilityIdentifier(ShellIDs.companyRemoveLogo)
                    }
                    Kit.Button(model.logoWrite == .setting ? CompanyWords.uploading : CompanyWords.chooseImage, size: .small, busy: model.logoWrite == .setting) {
                        model.chooseLogo()
                    }
                    .accessibilityIdentifier(ShellIDs.companyChooseLogo)
                }
                .disabled(model.logoWrite != nil || model.naming != nil)
            }
        }
    }
}

/// What the company and its page say, each once.
package enum CompanyWords {
    package static let nameCompany = "Name this company", rename = "Rename", naming = "Naming", name = "Name", logo = "Logo"
    package static let named = "On the rail and in Home, for everyone signed in here", unnamed = "Not named yet: everyone here reads Sail"
    package static let adminsChange = "An admin of this company names it and sets its logo."
    package static let logoNote = "Any image: Sail sends it as a square PNG of at most \(ServerLogo.mostBytes / 1024) KB."
    package static let monogram = "The monogram of its name", logoSet = "Its logo"
    package static let chooseImage = "Choose image", uploading = "Uploading", remove = "Remove", removing = "Removing"
}

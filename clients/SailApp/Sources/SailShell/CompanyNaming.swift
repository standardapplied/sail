import Observation
import SailAPI
import SailControls
import SailLook
import SailSession
import SwiftUI

/// What the window says of the company it is signed in to, and the naming of it (DESIGN-SYSTEM.md section 4): the company is the one
/// the server names in the person's read (`me.server.name`), or the server's answer to this person's naming of it while the server
/// read is still the one the answer was given over (the server pushes no new name: the next read of the person says it); `Sail` while
/// it names none. Name this company asks for the name in a sheet (``CompanyNamingSheet``) and sends it (`PATCH /v1/server`): Naming
/// while it is on its way; a refusal said under the name in the server's words; the answer ends the sheet.
@Observable
@MainActor
package final class CompanyNaming {
    /// The person's store; another one lets go of the answer and of the question.
    @ObservationIgnored var store: SessionStore? {
        didSet {
            guard store !== oldValue else { return }
            answered = nil
            end()
        }
    }

    /// Sends the naming as the person signed in; nil, no one is.
    @ObservationIgnored var send: @MainActor (Endpoint<Me.Server>) async throws(SailError) -> Me.Server = { _ throws(SailError) in throw .signIn(.signedOut) }
    /// The company changed by the answer: the window says it again.
    @ObservationIgnored var onChange: @MainActor () -> Void = {}

    /// The sheet asks for the name.
    package var asking = false {
        didSet { if !asking, oldValue { end() } }
    }

    /// The name as typed.
    package var typed = ""
    /// The server's refusal of the last naming, in its words.
    package private(set) var refusal: String?
    /// The naming under way, what a test awaits.
    package private(set) var sending: Task<Void, Never>?
    /// The server's answer to the naming, and the server as read when it was asked.
    @ObservationIgnored private var answered: (name: String?, over: Me.Server?)?

    package init() {}

    /// The company: the answer while the store's read of the server is the one it was given over, else the read's. What else of
    /// the person the store rewrites (a count, a channel's unread, a stream's event) leaves it.
    package var company: Company {
        if let answered, answered.over == store?.me?.server { return Company.named(answered.name) }
        return Company.named(store?.me?.server.name)
    }

    /// Name this company asked, once at a time.
    package func ask() {
        guard !asking else { return }
        typed = ""
        refusal = nil
        asking = true
    }

    /// Whether Name company sends: a name is typed and none is on its way.
    package var confirms: Bool {
        !name.isEmpty && sending == nil
    }

    private var name: String {
        typed.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Name company: the name typed sent, once at a time.
    package func confirm() {
        guard confirms else { return }
        let name = name, over = store?.me?.server
        refusal = nil
        sending = Task { [weak self, send] in
            let answer: Result<Me.Server, SailError>
            do throws(SailError) {
                answer = .success(try await send(try Endpoint.nameServer(name)))
            } catch {
                answer = .failure(error)
            }
            guard let self, !Task.isCancelled else { return }
            sending = nil
            answered(answer, over: over)
        }
    }

    private func answered(_ answer: Result<Me.Server, SailError>, over: Me.Server?) {
        switch answer {
        case let .success(server):
            answered = (server.name, over)
            asking = false
            onChange()
        case let .failure(error):
            refusal = error.description
        }
    }

    /// The question ended, by Cancel, the answer or another person: the naming under way let go.
    private func end() {
        sending?.cancel()
        sending = nil
        if asking { asking = false }
    }
}

/// Name this company: the company's name asked in a sheet, Name company sending it, its refusal said under the field.
struct CompanyNamingSheet: View {
    @Bindable var naming: CompanyNaming
    @Environment(\.look) private var look
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: Look.Space.m) {
            Text(CompanyWords.nameCompany)
                .font(.interface(.panelTitle))
                .foregroundStyle(Color(look.text))
            Text(CompanyWords.about)
                .font(.interface(.label))
                .foregroundStyle(Color(look.textSecondary))
                .fixedSize(horizontal: false, vertical: true)
            TextField(CompanyWords.name, text: $naming.typed)
                .textFieldStyle(.roundedBorder)
                .font(.interface(.label))
                .disabled(naming.sending != nil)
                .focused($focused)
                .onSubmit { naming.confirm() }
                .accessibilityIdentifier(CompanyWords.fieldID)
            if let refusal = naming.refusal {
                Text(refusal)
                    .font(.interface(.small))
                    .foregroundStyle(Color(look.error))
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: Look.Space.s) {
                Spacer(minLength: 0)
                Button(CompanyWords.cancel) { naming.asking = false }
                    .keyboardShortcut(.cancelAction)
                Button(naming.sending == nil ? CompanyWords.confirm : CompanyWords.naming) { naming.confirm() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!naming.confirms)
            }
        }
        .padding(Look.Space.xxl)
        .frame(width: ChannelsView.cardWidth)
        .background(Color(look.surfacePop))
        .onAppear { focused = true }
    }
}

/// What naming the company says, each once.
package enum CompanyWords {
    package static let nameCompany = "Name this company", name = "Name", confirm = "Name company", naming = "Naming", cancel = "Cancel"
    package static let about = "Everyone signed in to this control plane sees it on the rail."
    static let fieldID = "naming.name"
}

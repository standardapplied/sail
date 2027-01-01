import SailAPI
import SailPanels
import SailPhoneSession
import SailSession
import SailTerminal

/// The terminal into a named template's edit, as the hub holds it: whose template, what its page is called, and who edits it.
struct TemplateTerminal: Equatable {
    let slug: String
    let name: String
    let me: String
}

/// The terminals into templates being edited (WIRE.md 4zzb), each its editor's alone and one a template: asked by the slug, the server
/// choosing the editor's own shell there or a new one, held here as every terminal the person opened is and shown as a page of the
/// shell's path. It is in no list of terminals, so it is called by its template. A ticket starts a template that stopped, which only a
/// person's press may: Continue editing and Try again are presses, while a session opened again by itself (the app back after it was
/// let go) reads the template first and asks no ticket of one that stopped.
extension TerminalsHub {
    public nonisolated static func templateRow(_ slug: String) -> String {
        CloudTerminalsModel.id(thread: "template", session: slug)
    }

    /// Continue editing: the terminal into template `slug`, edited by `me`. `shown` is told its row's id once it is held, `refused`
    /// why it is not, or nothing where it was let go with nothing to say; asked again while one is on its way, only the later asker
    /// is told.
    public func openTemplate(
        _ slug: String, named: String, me: String, shown: @escaping @MainActor (String) -> Void, refused: @escaping @MainActor (String?) -> Void
    ) {
        let id = Self.templateRow(slug)
        templates[id] = TemplateTerminal(slug: slug, name: named, me: me)
        templatePresses.insert(id)
        if let held = kept[id] {
            if case .ended = held.link.phase {
                if let forgotten = kept.forget(id) { forgotten.link.detach() }
                (phases[id], entries[id]) = (nil, nil)
            } else {
                kept.use(id, held)
                if case .parked = held.link.phase { held.link.reconnectNow() }
                return shown(id)
            }
        }
        templateWaits[id] = TemplateWait(shown: shown, refused: refused)
        attachTemplate(id, pressed: true)
    }

    /// The edit of template `slug` is nobody's here to type in any more: its session is let go, one on its way too, and its asker
    /// told nothing.
    public func closeTemplate(_ slug: String) {
        let id = Self.templateRow(slug)
        guard templates[id] != nil else { return }
        openings.removeValue(forKey: id)?.task.cancel()
        if let held = kept.forget(id) { held.link.detach() }
        (phases[id], entries[id], templates[id]) = (nil, nil, nil)
        templatePresses.remove(id)
        pressedOpenings.remove(id)
        if selected == id { selected = nil }
        list.heldChanged()
        templateWaits.removeValue(forKey: id)?.refused(nil)
    }

    /// The header of template row `id`'s terminal; nil for any other row.
    func templateTitle(_ id: String) -> String? {
        templates[id].map { NamedTemplateWords.terminalTitle($0.name) }
    }

    /// Asks for the session of template row `id`, unless one is on its way. `pressed` says the person asked for it.
    func attachTemplate(_ id: String, pressed: Bool) {
        // One on its way by itself reads first and asks no ticket of a stopped template: the person's press takes its place.
        if pressed, !pressedOpenings.contains(id) { openings.removeValue(forKey: id)?.task.cancel() }
        guard openings[id] == nil, let template = templates[id], let signed = reach() else {
            if openings[id] == nil { templateRefused(id, Self.signedOut) }
            return
        }
        entries[id] = .connecting
        // One opened by itself carries no press over from the session let go.
        if pressed {
            pressedOpenings.insert(id)
        } else {
            templatePresses.remove(id)
            pressedOpenings.remove(id)
        }
        issued += 1
        let token = issued
        openings[id] = (token, Task { [weak self, links] in
            let made: Result<any SessionLink, SailError>
            do throws(SailError) {
                if !pressed { try await Self.stillTypes(template, client: signed.client) }
                let opened = try await links.template(template.slug, me: template.me, reach: signed) { [weak self] in
                    self?.templatePresses.remove(id) != nil
                }
                made = .success(opened.link)
                self?.templateAttached(made, id: id, session: opened.session, token: token)
            } catch {
                self?.templateAttached(.failure(error), id: id, session: "", token: token)
            }
        })
    }

    /// The template read says the edit is still `template.me`'s and runs: else no ticket is asked, which would start it.
    private static func stillTypes(_ template: TemplateTerminal, client: SailClient) async throws(SailError) {
        let read = try await client.send(.namedTemplate(template.slug))
        guard read.offers(me: template.me).terminal, let editing = read.template?.editing else { throw .refused(TemplateTickets.notEditing) }
        guard editing.phase == .known(.open) else { throw .refused(TemplateTickets.stopped) }
    }

    private func templateAttached(_ made: Result<any SessionLink, SailError>, id: String, session: String, token: Int) {
        let current = openings[id]?.token == token
        if current { openings[id] = nil }
        switch made {
        case let .success(link):
            guard current, entries[id] == .connecting, let template = templates[id] else { return link.detach() }
            let link = observe(link, id: id)
            kept.use(id, KeptTerminal(id: id, thread: Self.templatePlace(template.slug), session: session, link: link))
            entries[id] = .held
            link.setShown(selected == id)
            link.start()
            list.heldChanged()
            templateWaits.removeValue(forKey: id)?.shown(id)
        case let .failure(error):
            guard current, entries[id] == .connecting else { return }
            templateRefused(id, Self.words(error))
        }
    }

    /// The sessions on their way were let go: whoever waits on a template's is told `why`, so its button is offered again.
    func letGoTemplateWaits(saying why: String?) {
        let waits = templateWaits.values
        (templateWaits, templatePresses) = ([:], [])
        for wait in waits { wait.refused(why) }
    }

    private func templateRefused(_ id: String, _ why: String) {
        entries[id] = .failed(why)
        templatePresses.remove(id)
        templateWaits.removeValue(forKey: id)?.refused(why)
    }

    /// What the hub keeps a template's session under in place of a thread.
    private static func templatePlace(_ slug: String) -> String {
        "template:" + slug
    }

    static let signedOut = "Sign in again to open this terminal."
    static let letGoWhileAway = "The terminal was not opened while Sail was away. Try again."
}

/// Who waits on a template's terminal asked for.
struct TemplateWait {
    let shown: @MainActor (String) -> Void
    let refused: @MainActor (String?) -> Void
}

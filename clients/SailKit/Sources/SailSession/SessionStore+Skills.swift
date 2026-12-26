import SailAPI

extension SessionStore {
    /// A composer's `@` list offers the company's skills (WIRE.md 4p `GET /v1/skills`; a reference names one by its id, 4zg): they are
    /// read the first time a list asks, and again when that read failed; held, they are kept for the session and read again only as
    /// the stream says a skill changed. A list asks each time it opens, which reads nothing once they are held. Nothing unless the
    /// store ``asks``.
    public func wantSkills() {
        guard asks, skills == nil || skills?.failure != nil else { return }
        skills = .reading
        onChange(.skills)
        readSkills()
    }

    /// A skill was made, changed or deleted: the skills held are read again, kept shown meanwhile; none held, none is read.
    func skillsChanged() {
        guard skills?.value != nil else { return }
        readSkills()
    }

    /// Reads the skills; only the newest read's answer is taken, and a failed read again keeps the skills held.
    private func readSkills() {
        skillsAsked += 1
        let number = skillsAsked
        spawn { [self] in
            let read: PageRead<[Skill]>?
            do throws(SailError) {
                read = .read(try await client.send(.skills).skills)
            } catch {
                read = Task.isCancelled || ends(error) ? nil : .failed(error)
            }
            guard !Task.isCancelled, number == skillsAsked, let read, skills != nil else { return }
            if read.value != nil || skills?.value == nil { skills = read }
            onChange(.skills)
        }
    }
}

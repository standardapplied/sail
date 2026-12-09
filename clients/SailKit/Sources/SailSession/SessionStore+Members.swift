import SailAPI

extension SessionStore {
    /// What `id`, a person or an agent of `channel`, is called there; one who left is still named. Nil while the channel's members
    /// are not held, or when they do not list `id`.
    public func name(of id: String, in channel: String) -> String? {
        members[channel]?.first { $0.id == id }?.name
    }

    /// A member as the server tells it now, in a channel whose members are held: the one held is replaced, or one new is added.
    func place(_ member: Member, at cursor: Cursor) {
        guard let list = members[member.channelID], fresh(&listsAt[member.channelID], cursor) else { return }
        members[member.channelID] = list.contains { $0.id == member.id } ? list.map { $0.id == member.id ? member : $0 } : list + [member]
    }
}

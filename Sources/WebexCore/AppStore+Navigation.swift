extension AppStore {
    /// Conversations in the order the sidebar lists them.
    public var sidebarSpaces: [Space] {
        if section == .teams {
            let channels = spaces.filter { $0.kind == .channel }
            let known = Set(teams.map(\.id))
            return teams.flatMap { team in channels.filter { $0.teamId == team.id } }
                + channels.filter { !known.contains($0.teamId ?? "") }
        }
        let matching = matchingSpaces
        guard filter == .all else { return matching }
        return matching.filter { favorites.contains($0.id) } + matching.filter { !favorites.contains($0.id) }
    }

    /// Selects the conversation `offset` rows away, stopping at the ends of the list.
    public func selectSpace(offset: Int) async {
        let list = sidebarSpaces
        guard !list.isEmpty else { return }
        let index = list.firstIndex { $0.id == selectedSpaceId }.map { min(max($0 + offset, 0), list.count - 1) } ?? 0
        await selectSpace(list[index], inTeams: section == .teams)
    }

    /// Selects the next unread, unmuted conversation after the current one, wrapping around.
    public func selectNextUnread() async {
        let list = sidebarSpaces
        let start = (list.firstIndex { $0.id == selectedSpaceId } ?? -1) + 1
        guard let next = (list[start...] + list[..<start]).first(where: { $0.unreadCount > 0 && !muted.contains($0.id) })
        else { return }
        await selectSpace(next, inTeams: section == .teams)
    }
}

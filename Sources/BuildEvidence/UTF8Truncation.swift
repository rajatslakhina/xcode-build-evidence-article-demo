extension String {
    /// Returns a prefix of at most `limit` UTF-8 bytes that never splits a character.
    /// When it has to cut, it ends with "…" (3 bytes), still within `limit`.
    func truncatedToUTF8(_ limit: Int) -> String {
        guard limit > 0 else { return "" }
        if utf8.count <= limit { return self }
        let ellipsis = "…"
        let room = limit - ellipsis.utf8.count
        guard room > 0 else { return "" }
        var result = ""
        var used = 0
        for character in self {
            let size = String(character).utf8.count
            if used + size > room { break }
            result.append(character)
            used += size
        }
        return result + ellipsis
    }
}

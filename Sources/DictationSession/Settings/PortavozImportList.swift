/// One dictionary list of an import: its new entries, the free slots and the entries chosen to fill them.
struct PortavozImportList {
    struct Entry: Identifiable {
        let id: String
        var replacement: String?

        var label: String { replacement.map { "\(id) → \($0)" } ?? id }
    }

    let entries: [Entry]
    let slots: Int
    let isChoosing: Bool
    let chosen: Set<String>

    /// A list that fits is taken whole. One that overflows starts with nothing chosen, and once the user
    /// has `picked` it stays a choice even if everything fits later.
    init(entries: [Entry], slots: Int, picked: Set<String>?) {
        self.entries = entries
        self.slots = slots
        isChoosing = entries.count > slots || (picked != nil && !entries.isEmpty)
        let ids = entries.map(\.id)
        chosen = isChoosing ? Set(ids.filter { picked?.contains($0) == true }.prefix(slots)) : Set(ids)
    }

    /// Entries a full list keeps out. While a slot is free, the list is not full.
    var leftOut: Int { chosen.count < slots ? 0 : entries.count - slots }

    func canToggle(_ entry: Entry) -> Bool { chosen.contains(entry.id) || chosen.count < slots }
}

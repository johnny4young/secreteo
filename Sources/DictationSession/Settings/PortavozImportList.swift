/// One dictionary list of an import: its new entries, the free slots and the entries chosen to fill them.
struct PortavozImportList {
    struct Entry: Identifiable {
        let id: String
        var replacement: String?

        var label: String { replacement.map { "\(id) → \($0)" } ?? id }
    }

    let entries: [Entry]
    let slots: Int
    let chosen: Set<String>

    /// `picked` is `nil` until the user changes a choice, and counts only while the list overflows.
    init(entries: [Entry], slots: Int, picked: Set<String>?) {
        self.entries = entries
        self.slots = slots
        let picked = entries.count > slots ? picked : nil
        chosen = Set(entries.map(\.id).filter { picked?.contains($0) ?? true }.prefix(slots))
    }

    var overflows: Bool { entries.count > slots }
    var leftOut: Int { entries.count - chosen.count }

    func canToggle(_ entry: Entry) -> Bool { chosen.contains(entry.id) || chosen.count < slots }
}

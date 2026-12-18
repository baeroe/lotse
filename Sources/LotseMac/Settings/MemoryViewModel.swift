import Foundation
import LotseCore
import Observation

/// Reiter „Gedächtnis“: zeigt den wirksamen Stand (nie unbestätigte Einträge von außen); Änderungen gelten sofort.
@Observable public final class MemoryViewModel {
    private let store: MemoryStore

    public private(set) var entries: [String] = []
    /// So viele älteste Einträge passen nicht mehr in den Prompt.
    public private(set) var dropped = 0
    public private(set) var saveError: String?
    /// memory.md ist nicht lesbar: Lotse ändert sie nicht (`MemoryStore.problem`).
    public private(set) var fileProblem: String?
    /// Nach jeder Änderung aus dem Reiter, z. B. um eine offene Frage neu zu bewerten.
    @ObservationIgnored public var onChanged: () -> Void = {}

    public init(store: MemoryStore) { self.store = store }

    public var hint: String? {
        guard dropped > 0 else { return nil }
        return dropped == 1
            ? L("Der älteste Eintrag passt nicht mehr in die %lld Zeichen für Lotse und wird nicht genutzt.", MemoryStore.promptLimit)
            : L("Die %lld ältesten Einträge passen nicht mehr in die %lld Zeichen für Lotse und werden nicht genutzt.", dropped, MemoryStore.promptLimit)
    }

    public func reload() async {
        entries = await store.entries
        dropped = await store.forPrompt.dropped
        fileProblem = await store.problem?.text
    }

    public func add(_ text: String) async {
        let entry = MemoryStore.sanitize(text)
        guard !entry.isEmpty else { return }
        await change { $0.contains(entry) ? $0 : $0 + [entry] }
    }

    public func edit(at index: Int, to text: String) async {
        guard entries.indices.contains(index) else { return }
        await edit(entries[index], to: text)
    }

    /// Nach Wert: trifft den angezeigten Eintrag, auch wenn sich die Liste inzwischen geändert hat. Leer heißt löschen;
    /// gibt es den neuen Text schon, fällt der alte Eintrag weg (keine Doppel).
    public func edit(_ old: String, to text: String) async {
        let new = MemoryStore.sanitize(text)
        guard new != old else { return }
        await change { list in
            var list = list
            guard let i = list.firstIndex(of: old) else { return list }
            if new.isEmpty || list.contains(new) { list.remove(at: i) } else { list[i] = new }
            return list
        }
    }

    // MARK: Entwürfe (Text in den Feldern, noch nicht gespeichert)

    /// Feld „Neuer Eintrag“.
    public var newEntry = ""
    /// Geänderter Text je angezeigtem Eintrag.
    private var drafts: [String: String] = [:]

    public func draft(for entry: String) -> String { drafts[entry] ?? entry }
    public func setDraft(_ text: String, for entry: String) { drafts[entry] = text == entry ? nil : text }

    /// Enter oder Fokus weg in einer Zeile.
    public func commitDraft(for entry: String) async {
        guard let text = drafts.removeValue(forKey: entry) else { return }
        await edit(entry, to: text)
    }

    public func addNewEntry() async {
        let text = newEntry
        newEntry = ""
        await add(text)
    }

    /// Fenster zu: alles Angefangene speichern.
    public func commitDrafts() async {
        for entry in Array(drafts.keys) { await commitDraft(for: entry) }
        if !MemoryStore.sanitize(newEntry).isEmpty { await addNewEntry() }
    }

    public func delete(at index: Int) async {
        guard entries.indices.contains(index) else { return }
        let old = entries[index]
        await change { list in
            var list = list
            if let i = list.firstIndex(of: old) { list.remove(at: i) }
            return list
        }
    }

    private func change(_ edit: @escaping @Sendable ([String]) -> [String]) async {
        do {
            try await store.update(edit)
            saveError = nil
        } catch {
            saveError = L("Nicht gespeichert: %@", error.localizedDescription)
        }
        await reload()
        onChanged()
    }
}

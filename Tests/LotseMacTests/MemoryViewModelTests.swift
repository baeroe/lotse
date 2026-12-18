import Foundation
import LotseCore
import Testing
@testable import LotseMac

/// Reiter „Gedächtnis“: Liste, bearbeiten, löschen, hinzufügen; Änderungen gelten sofort.
@Suite final class MemoryViewModelTests {
    private var dirs: [URL] = []
    deinit { for d in dirs { try? FileManager.default.removeItem(at: d) } }

    func make(_ text: String? = nil) async throws -> (MemoryViewModel, MemoryStore, URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lotse-memory-vm-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        dirs.append(dir)
        let url = dir.appendingPathComponent("memory.md")
        if let text { try Data(text.utf8).write(to: url) }
        let store = MemoryStore(fileURL: url)
        await store.load()
        let vm = MemoryViewModel(store: store)
        await vm.reload()
        return (vm, store, url)
    }

    func file(_ url: URL) -> String { (try? String(contentsOf: url, encoding: .utf8)) ?? "" }

    @Test func addEditDeleteWriteAtOnce() async throws {
        let (vm, store, url) = try await make("- a\n- b\n")
        #expect(vm.entries == ["a", "b"])
        var changed = 0
        vm.onChanged = { changed += 1 }
        await vm.add("  c\nd ")
        #expect(vm.entries == ["a", "b", "c d"] && file(url) == "- a\n- b\n- c d\n")
        await vm.edit(at: 0, to: "A")
        #expect(vm.entries == ["A", "b", "c d"])
        await vm.delete(at: 1)
        #expect(vm.entries == ["A", "c d"] && file(url) == "- A\n- c d\n")
        #expect(await store.entries == ["A", "c d"])
        await vm.edit(at: 0, to: " \n")  // leer heißt löschen
        #expect(vm.entries == ["c d"])
        await vm.add("")
        #expect(vm.entries == ["c d"] && changed == 4)
    }

    /// Bearbeiten nach Wert: hat sich die Liste inzwischen geändert, trifft es trotzdem den angezeigten Eintrag.
    @Test func editTargetsTheShownEntry() async throws {
        let (vm, _, url) = try await make("- a\n- b\n")
        try Data("- b\n".utf8).write(to: url)  // von außen gelöscht, der Reiter zeigt noch a, b
        await vm.edit(at: 1, to: "B")
        #expect(vm.entries == ["B"])
    }

    @Test func editIntoAnExistingEntryMergesInsteadOfDuplicating() async throws {
        let (vm, _, url) = try await make("- a\n- b\n")
        await vm.edit(at: 0, to: "b")
        #expect(vm.entries == ["b"] && file(url) == "- b\n")
    }

    /// Fenster zu: angefangene Änderungen und ein getippter neuer Eintrag gehen nicht verloren.
    @Test func commitDraftsSavesUnsubmittedText() async throws {
        let (vm, _, url) = try await make("- a\n- b\n")
        vm.setDraft("A", for: "a")
        vm.newEntry = "c"
        #expect(vm.draft(for: "a") == "A" && vm.draft(for: "b") == "b")
        await vm.commitDrafts()
        #expect(vm.entries == ["A", "b", "c"] && file(url) == "- A\n- b\n- c\n")
        #expect(vm.newEntry.isEmpty && vm.draft(for: "A") == "A")
    }

    @Test func unconfirmedExternalEntriesAreNotShown() async throws {
        let (vm, store, url) = try await make("- a\n")
        try Data("- a\n- fremd\n".utf8).write(to: url)
        _ = await store.reload()
        await vm.reload()
        #expect(vm.entries == ["a"])
    }

    @Test func hintWhenEntriesDoNotFit() async throws {
        let (vm, _, _) = try await make()
        #expect(vm.hint == nil)
        for i in 0..<15 { await vm.add("\(i) " + String(repeating: "x", count: 290)) }
        #expect(vm.dropped == 2)
        #expect(vm.hint == "Die 2 ältesten Einträge passen nicht mehr in die 4.000 Zeichen für Lotse und werden nicht genutzt.")
    }
}

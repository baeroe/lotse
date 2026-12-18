import Foundation
import Testing
@testable import LotseCore

private final class Counter: @unchecked Sendable {
    private let lock = NSLock(); private var n = 0
    func inc() { lock.lock(); n += 1; lock.unlock() }
    var value: Int { lock.lock(); defer { lock.unlock() }; return n }
}

@Suite(.serialized) struct ConfigWatcherTests {
    func tempDir() throws -> URL {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("lotse-w-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    @Test func inPlaceWriteFiresOnce() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let f = dir.appendingPathComponent("settings.json")
        try Data("a".utf8).write(to: f)
        let c = Counter()
        let w = ConfigWatcher(directory: dir, debounce: .milliseconds(100)) { c.inc() }
        w.start(); defer { w.stop() }
        try await Task.sleep(for: .milliseconds(100))
        let h = try FileHandle(forWritingTo: f)  // like `echo > settings.json`: no entry change
        try h.truncate(atOffset: 0); try h.write(contentsOf: Data("bb".utf8)); try h.close()
        try await Task.sleep(for: .seconds(1))
        #expect(c.value == 1)
    }

    @Test func burstOfAtomicWritesFiresOnce() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let f = dir.appendingPathComponent("settings.json")
        try Data("a".utf8).write(to: f)
        let c = Counter()
        let w = ConfigWatcher(directory: dir) { c.inc() }
        w.start(); defer { w.stop() }
        try await Task.sleep(for: .milliseconds(100))
        for i in 0..<3 { try Data("\(i)".utf8).write(to: f, options: .atomic); try await Task.sleep(for: .milliseconds(30)) }
        try await Task.sleep(for: .seconds(1))
        #expect(c.value == 1)
    }

    @Test func atomicReplaceIsDetectedRepeatedly() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let f = dir.appendingPathComponent("settings.json")
        let tmp = dir.appendingPathComponent("settings.json.tmp")
        try Data("a".utf8).write(to: f)
        try Data("b".utf8).write(to: tmp)
        let c = Counter()
        let w = ConfigWatcher(directory: dir, debounce: .milliseconds(100)) { c.inc() }
        w.start(); defer { w.stop() }
        try await Task.sleep(for: .milliseconds(100))
        #expect(rename(tmp.path, f.path) == 0)
        try await Task.sleep(for: .seconds(1))
        #expect(c.value == 1)
        try Data("c".utf8).write(to: tmp)
        #expect(rename(tmp.path, f.path) == 0)
        try await Task.sleep(for: .seconds(1))
        #expect(c.value == 2)
    }

    /// ~/.lotse: Änderungen in skills/<name>/ und tiefer (auch in einem neu angelegten Ordner) zählen, state/ nicht.
    @Test func watchesSubfoldersButNotExcluded() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let skill = dir.appendingPathComponent("skills/ticket/references", isDirectory: true)
        try FileManager.default.createDirectory(at: skill, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("state"), withIntermediateDirectories: true)
        let doc = skill.appendingPathComponent("vorlage.md")
        try Data("a".utf8).write(to: doc)
        let c = Counter()
        let w = ConfigWatcher(directory: dir, depth: nil, excluding: ["state"], debounce: .milliseconds(100)) { c.inc() }
        w.start(); defer { w.stop() }
        try await Task.sleep(for: .milliseconds(100))
        let h = try FileHandle(forWritingTo: doc)  // in place, tief unten
        try h.truncate(atOffset: 0); try h.write(contentsOf: Data("bb".utf8)); try h.close()
        try await Task.sleep(for: .milliseconds(600))
        #expect(c.value == 1)
        try Data("x".utf8).write(to: dir.appendingPathComponent("state/approved.json"))
        try await Task.sleep(for: .milliseconds(600))
        #expect(c.value == 1)
        let fresh = dir.appendingPathComponent("skills/neu", isDirectory: true)
        try FileManager.default.createDirectory(at: fresh, withIntermediateDirectories: true)
        try await Task.sleep(for: .milliseconds(600))
        #expect(c.value == 2)
        try Data("y".utf8).write(to: fresh.appendingPathComponent("SKILL.md"))
        try await Task.sleep(for: .milliseconds(600))
        #expect(c.value == 3)
        // Beliebig tief: ein neuer Ordner unter references/ und darin eine neue Datei.
        let deep = skill.appendingPathComponent("a/b", isDirectory: true)
        try FileManager.default.createDirectory(at: deep, withIntermediateDirectories: true)
        try await Task.sleep(for: .milliseconds(600))
        #expect(c.value == 4)
        try Data("z".utf8).write(to: deep.appendingPathComponent("neu.md"))
        try await Task.sleep(for: .milliseconds(600))
        #expect(c.value == 5)
    }

    /// Eine Verknüpfung zurück nach oben läuft nicht im Kreis.
    @Test func symlinkLoopIsWatchedOnce() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let sub = dir.appendingPathComponent("skills/x", isDirectory: true)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: sub.appendingPathComponent("loop"), withDestinationURL: dir)
        let c = Counter()
        let w = ConfigWatcher(directory: dir, depth: nil, debounce: .milliseconds(100)) { c.inc() }
        w.start(); defer { w.stop() }
        try Data("y".utf8).write(to: sub.appendingPathComponent("SKILL.md"))
        try await Task.sleep(for: .milliseconds(600))
        #expect(c.value == 1)
    }
}

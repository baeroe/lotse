import Foundation
import Testing
@testable import LotseCore

@Suite struct ScratchpadTests {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lotse-scratch-\(UUID().uuidString)", isDirectory: true)
    var pad: Scratchpad { Scratchpad(root: dir.appendingPathComponent("scratch", isDirectory: true)) }

    func cleanup() { try? FileManager.default.removeItem(at: dir) }

    private func mode(_ path: String) -> mode_t {
        var st = stat()
        _ = lstat(path, &st)
        return st.st_mode & 0o777
    }

    private func touch(_ path: String, age: TimeInterval, bytes: Int = 1) throws {
        try Data(repeating: 1, count: bytes).write(to: URL(fileURLWithPath: path))
        let t = Date().addingTimeInterval(-age)
        try FileManager.default.setAttributes([.modificationDate: t], ofItemAtPath: path)
    }

    @Test func standardLivesInCachesNotInTests() {
        #expect(LotsePaths.scratchDirectory.path.hasSuffix("/Library/Caches/dev.hauss.lotse/scratch"))
    }

    @Test func prepareCreatesPrivateFolderAndRestrictsWiderOne() throws {
        defer { cleanup() }
        try pad.prepare()
        #expect(mode(pad.path) == 0o700)
        chmod(pad.path, 0o755)
        try pad.prepare()
        #expect(mode(pad.path) == 0o700)
        // Ohne Verknüpfungen auf dem Weg (Temp liegt unter /var → /private/var).
        #expect(pad.path.hasPrefix("/private/") || !pad.path.hasPrefix("/var/"))
    }

    @Test func prepareRefusesSymlinkInItsPlace() throws {
        defer { cleanup() }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let elsewhere = dir.appendingPathComponent("elsewhere")
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: pad.root, withDestinationURL: elsewhere)
        #expect(throws: (any Error).self) { try pad.prepare() }
    }

    @Test func writeNeverOverwritesAndNamesByTime() throws {
        defer { cleanup() }
        let date = ISO8601DateFormatter().date(from: "2026-12-18T09:30:05+01:00")!
        let berlin = TimeZone(identifier: "Europe/Berlin")!
        let a = try pad.write(Data([1]), prefix: "screenshot", ext: "png", date: date, timeZone: berlin)
        let b = try pad.write(Data([2]), prefix: "screenshot", ext: "png", date: date, timeZone: berlin)
        #expect(a == pad.path + "/screenshot-20261218-093005.png")
        #expect(b == pad.path + "/screenshot-20261218-093005-2.png")
        #expect(try Data(contentsOf: URL(fileURLWithPath: a)) == Data([1]))
        #expect(mode(a) == 0o600)
    }

    @Test func pruneRemovesOldThenOldestOverLimitWithoutFollowingLinks() throws {
        defer { cleanup() }
        try pad.prepare()
        let outside = dir.appendingPathComponent("outside.txt")
        try Data([9]).write(to: outside)
        let p = pad.path
        try touch(p + "/old.txt", age: 8 * 86_400)
        try FileManager.default.createDirectory(atPath: p + "/olddir", withIntermediateDirectories: true)
        try touch(p + "/olddir/inner", age: 9 * 86_400)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-9 * 86_400)], ofItemAtPath: p + "/olddir")
        try FileManager.default.createSymbolicLink(atPath: p + "/oldlink", withDestinationPath: outside.path)
        // Verknüpfungen bekommen die Zeit per lutimes nicht über FileManager; alt machen über eine eigene Zeit.
        var times = [timeval(tv_sec: Int(Date().addingTimeInterval(-10 * 86_400).timeIntervalSince1970), tv_usec: 0),
                     timeval(tv_sec: Int(Date().addingTimeInterval(-10 * 86_400).timeIntervalSince1970), tv_usec: 0)]
        lutimes(p + "/oldlink", &times)
        try touch(p + "/mid.txt", age: 2 * 86_400, bytes: 600)
        try touch(p + "/new.txt", age: 60, bytes: 600)
        pad.prune(maxBytes: 1000)
        let left = try FileManager.default.contentsOfDirectory(atPath: p).sorted()
        #expect(left == ["new.txt"])
        #expect(FileManager.default.fileExists(atPath: outside.path))  // Ziel der Verknüpfung bleibt
    }

    @Test func clearEmptiesButKeepsFolder() throws {
        defer { cleanup() }
        try pad.prepare()
        try touch(pad.path + "/a", age: 0)
        try FileManager.default.createDirectory(atPath: pad.path + "/d/e", withIntermediateDirectories: true)
        pad.clear()
        #expect(try FileManager.default.contentsOfDirectory(atPath: pad.path).isEmpty)
    }
}

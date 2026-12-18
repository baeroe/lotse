import Foundation
import Testing
@testable import LotseCore

/// Dateien und Ziele in der Rückfrage (Freiheit-Design B3). Temp-Ordner, nie das echte Zuhause.
@Suite struct FileMentionsTests {
    struct Home {
        let root: String
        init() throws {
            let base = FileManager.default.temporaryDirectory.appendingPathComponent("lotse-mentions-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: base.appendingPathComponent("Desktop"), withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: base.appendingPathComponent("scratch"), withIntermediateDirectories: true)
            root = base.path
            try Data(repeating: 1, count: 2048).write(to: URL(fileURLWithPath: root + "/Desktop/bericht.pdf"))
            try Data("x".utf8).write(to: URL(fileURLWithPath: root + "/scratch/screenshot-1.png"))
        }
        func cleanup() { try? FileManager.default.removeItem(atPath: root) }
    }

    @Test func pathsInArgumentsWithSize() throws {
        let h = try Home(); defer { h.cleanup() }
        let args: JSONValue = .object(["title": .string("Bericht"), "attachments": .array([.string("~/Desktop/bericht.pdf"),
                                       .string(h.root + "/Desktop/fehlt.pdf"), .string(h.root + "/Desktop")]),
                                       "file": .string("file://" + h.root + "/Desktop/bericht.pdf")])
        let files = FileMentions.files(in: args, home: h.root)
        #expect(files.map(\.name) == ["bericht.pdf"] && files.first?.bytes == 2048)
        let lines = FileMentions.lines(files, target: "tracker")
        #expect(lines.count == 2 && lines[0].hasPrefix(L("Datei: %@ (%@)", "bericht.pdf", "").dropLast(2)) && lines[1] == L("Geht an: %@", "tracker"))
        #expect(FileMentions.lines([], target: "tracker").isEmpty)
    }

    @Test func filesAndHostsInACommand() throws {
        let h = try Home(); defer { h.cleanup() }
        let command = "curl -sS -F file=@screenshot-1.png -F 'doc=@~/Desktop/bericht.pdf' https://files.example/upload && curl http://files.example/x https://api.example"
        let files = FileMentions.files(inCommand: command, home: h.root, base: h.root + "/scratch")
        #expect(files.map(\.name) == ["screenshot-1.png", "bericht.pdf"])
        #expect(FileMentions.hosts(inCommand: command) == ["files.example", "api.example"])
        #expect(FileMentions.files(inCommand: "ls -la", home: h.root, base: h.root + "/scratch").isEmpty)
    }
}

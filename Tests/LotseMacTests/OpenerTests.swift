import Foundation
import Testing
import LotseCore
@testable import LotseMac

/// Nur reine Helfer; es wird nichts geöffnet.
@Suite struct OpenerTests {
    @Test func appIsFoundInTheFirstFolderThatHasIt() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let first = root.appendingPathComponent("first"), second = root.appendingPathComponent("second")
        for url in [first.appendingPathComponent("Other.app"), second.appendingPathComponent("Foo.app"),
                    second.appendingPathComponent("Other.app")] {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }
        #expect(Opener.appURL(named: "Other", in: [first, second])?.standardizedFileURL
                == first.appendingPathComponent("Other.app").standardizedFileURL)
        #expect(Opener.appURL(named: "Foo", in: [first, second])?.standardizedFileURL
                == second.appendingPathComponent("Foo.app").standardizedFileURL)
        #expect(Opener.appURL(named: "Fehlt", in: [first, second]) == nil)
    }
}

@Suite struct OpenerInstalledTests {
    @Test func installedAppsFromTheFoldersFirstWins() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let first = root.appendingPathComponent("first"), second = root.appendingPathComponent("second")
        for url in [first.appendingPathComponent("Google Chrome.app"), second.appendingPathComponent("Google Chrome.app"),
                    second.appendingPathComponent("Safari.app"), second.appendingPathComponent("readme.txt")] {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }
        let apps = Opener.installed(in: [first, second, root.appendingPathComponent("fehlt")])
        #expect(apps.map(\.name) == ["Google Chrome", "Safari"])
        #expect(AppNameMatch.resolve("chrome", among: apps) == .found("Google Chrome"))
    }
}

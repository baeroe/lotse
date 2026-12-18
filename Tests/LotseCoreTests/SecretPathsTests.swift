import Foundation
import Testing
@testable import LotseCore

/// Sperrliste (Freiheit-Design A4): Geheimnis-Orte, aufgelöst wie das Dateisystem sie sieht.
struct SecretPathsTests {
    /// Ein Temp-Ordner als Zuhause (aufgelöst, wegen /var → /private/var) und ein Lotse-Zuhause darin.
    struct Home {
        let root: URL
        let paths: SecretPaths
        init() throws {
            let base = FileManager.default.temporaryDirectory.appendingPathComponent("lotse-secret-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: base.appendingPathComponent(".ssh"), withIntermediateDirectories: true)
            root = base
            paths = SecretPaths(home: base.path, lotseHome: base.appendingPathComponent("lotse-home").path)
        }
        func cleanup() { try? FileManager.default.removeItem(at: root) }
        func p(_ rel: String) -> String { root.appendingPathComponent(rel).path }
    }

    @Test func protectedFoldersAndEverythingBelow() throws {
        let h = try Home(); defer { h.cleanup() }
        for rel in [".ssh", ".ssh/id_ed25519", ".ssh/config", ".gnupg/private-keys-v1.d/x", ".aws/credentials", ".config/gh/hosts.yml",
                    ".mcp-auth/token.json", "Library/Keychains/login.keychain-db", "Library/Cookies/x",
                    "Library/Containers/com.apple.Safari/Data/Library/Cookies/y", ".netrc", "lotse-home/state/approved.json",
                    ".lotse/state"] {
            #expect(h.paths.protects(h.p(rel)), "\(rel)")
        }
    }

    @Test func neighboursAndParentsStayAllowed() throws {
        let h = try Home(); defer { h.cleanup() }
        for rel in ["", "Library", ".config", ".config/ghostty/config", ".sshx/a", "Documents/ssh.txt", ".netrc-backup.txt",
                    "lotse-home/tools/x", "lotse-home", "Library/Application Support/App/settings.json"] {
            #expect(!h.paths.protects(h.p(rel)), "\(rel)")
        }
        #expect(!h.paths.protects("/etc/hosts") && !h.paths.protects("/tmp/notes.txt"))
    }

    @Test func browserFilesUnderLibraryByName() throws {
        let h = try Home(); defer { h.cleanup() }
        for rel in ["Library/Application Support/Google/Chrome/Default/Cookies", "Library/Application Support/Google/Chrome/Default/Login Data",
                    "Library/Application Support/BraveSoftware/Brave-Browser/Profile 1/Web Data",
                    "Library/Application Support/Firefox/Profiles/a.default/logins.json",
                    "Library/Application Support/Firefox/Profiles/a.default/key4.db",
                    "Library/Application Support/Firefox/Profiles/a.default/cookies.sqlite"] {
            #expect(h.paths.protects(h.p(rel)), "\(rel)")
        }
        // Außerhalb von ~/Library ist „Cookies“ ein gewöhnlicher Name.
        #expect(!h.paths.protects(h.p("Documents/Cookies")))
    }

    @Test func namesAnywhere() throws {
        let h = try Home(); defer { h.cleanup() }
        for p in [h.p("projects/app/.env"), h.p("projects/app/.env.local"), "/srv/certs/server.pem", "/srv/tls.key", h.p("backup/id_rsa")] {
            #expect(h.paths.protects(p), "\(p)")
        }
        for p in [h.p("projects/app/env.txt"), "/srv/certs/server.crt", "/srv/keys.txt", h.p("projects/ids/x"), h.p("projects/my.env")] {
            #expect(!h.paths.protects(p), "\(p)")
        }
    }

    @Test func homeVariantsAndURLs() throws {
        let h = try Home(); defer { h.cleanup() }
        for v in ["~/.ssh/id_ed25519", "~/.aws", "$HOME/.netrc", "${HOME}/.gnupg", "file://" + h.p(".ssh/config"),
                  "file://" + h.p(".ssh").replacingOccurrences(of: ".ssh", with: "%2Essh") + "/x"] {
            #expect(h.paths.protects(v), "\(v)")
        }
        #expect(!h.paths.protects("~/Documents/report.pdf"))
    }

    @Test func dotDotAndCaseAndUnicode() throws {
        let h = try Home(); defer { h.cleanup() }
        #expect(h.paths.protects(h.p("Documents/../.ssh/id_rsa")))
        #expect(h.paths.protects(h.p(".SSH/ID_ED25519")))
        #expect(h.paths.protects(h.p("Library/KEYCHAINS/x")))
        #expect(h.paths.protects(h.p("projects/.ENV")))
        // Zerlegte und zusammengesetzte Umlaute sind auf APFS derselbe Name.
        let composed = SecretPaths(home: h.root.appendingPathComponent("Grün").path, lotseHome: nil)
        #expect(composed.protects(h.root.appendingPathComponent("Gru\u{0308}n/.ssh/x").path))
    }

    /// Eine Verknüpfung auf einen gesperrten Ort ist gesperrt – auch, wenn der Rest dahinter noch nicht existiert.
    @Test func symlinksAreResolved() throws {
        let h = try Home(); defer { h.cleanup() }
        let link = h.root.appendingPathComponent("harmlos")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: h.root.appendingPathComponent(".ssh"))
        #expect(h.paths.protects(link.path))
        #expect(h.paths.protects(link.appendingPathComponent("gibt-es-nicht/noch-nicht").path))
        // Über /var (→ /private/var) erreicht: gleicher Ort.
        let raw = "/var" + h.p(".ssh/x").replacingOccurrences(of: "/private/var", with: "")
        if h.root.path.hasPrefix("/private/var") { #expect(h.paths.protects(raw)) }
    }

    /// Nur Text-Werte, die wie ein Pfad aussehen, auch verschachtelt; Freitext mit Pfad darin nicht.
    @Test func argumentsAreScannedForPathLikeValues() throws {
        let h = try Home(); defer { h.cleanup() }
        let args: JSONValue = .object([
            "title": .string("Fix ~/.ssh/config Doku"),  // Freitext (Leerzeichen, beginnt nicht mit einem Pfad)
            "files": .array([.string("~/Documents/a.txt"), .object(["path": .string("~/.ssh/id_ed25519")])]),
        ])
        #expect(h.paths.firstProtected(in: args) == "~/.ssh/id_ed25519")
        #expect(h.paths.firstProtected(in: .object(["title": .string("Fix ~/.ssh/config Doku")])) == nil)
        #expect(h.paths.firstProtected(in: .object(["p": .string("config/.env")])) == "config/.env")  // relativ: nur Namen
        #expect(h.paths.firstProtected(in: .object(["p": .string(".env")])) == ".env")
        #expect(h.paths.firstProtected(in: .object(["id": .string("id_42"), "n": .number(3)])) == nil)  // kein Pfad
        #expect(h.paths.firstProtected(in: .object(["p": .string("~/.ssh/x\nmehr")])) == nil)  // mehrzeilig: Text
        #expect(h.paths.firstProtected(in: .object(["p": .string("/" + String(repeating: "a", count: 1100) + "/.ssh")])) == nil)
    }

    @Test func standardUsesTheRealHomeAndLotseHome() {
        let s = SecretPaths.standard(lotseHome: LotseHome(root: URL(fileURLWithPath: "/tmp/irgendwo-lotse")))
        #expect(s.protects("~/.ssh/id_rsa") && s.protects("/tmp/irgendwo-lotse/state/approved.json"))
        #expect(!s.protects("/tmp/irgendwo-lotse/tools/x"))
    }

    /// Nachtrag Paket B: weitere Token- und Passwort-Orte.
    @Test func moreTokenPlaces() throws {
        let h = try Home(); defer { h.cleanup() }
        for rel in [".kube/config", ".git-credentials", ".npmrc", ".docker/config.json", ".pypirc", ".config/op/config",
                    ".password-store/mail/gpg.gpg"] {
            #expect(h.paths.protects(h.p(rel)), "\(rel)")
        }
        for rel in [".kube/cache/x", ".docker/contexts/meta.json", ".config/opencode/x", ".npmrc-notes.txt"] {
            #expect(!h.paths.protects(h.p(rel)), "\(rel)")
        }
    }

    /// Öffentliche Zertifikatsbündel sind kein Geheimnis (sonst ginge in der Shell kein HTTPS).
    @Test func publicCertificateBundlesStayReadable() throws {
        let h = try Home(); defer { h.cleanup() }
        for p in ["/etc/ssl/cert.pem", h.p(".local/share/py/site-packages/certifi/cacert.pem"), "/opt/homebrew/etc/ca-certificates/cert.pem"] {
            #expect(!h.paths.protects(p), "\(p)")
        }
        #expect(h.paths.protects(h.p(".ssh/cert.pem")))  // im gesperrten Ordner bleibt es gesperrt
        #expect(h.paths.protects("/srv/client.pem"))
    }

    /// Seatbelt-Regeln aus derselben Liste: Ordner als Regex mit Zeichenklassen, Namen, Bibliotheks-Dateien, CA-Bündel frei.
    @Test func seatbeltRulesComeFromTheSameList() throws {
        let h = try Home(); defer { h.cleanup() }
        let rules = h.paths.seatbeltRules()
        #expect(rules.hasPrefix("(deny file-read-data\n"))
        #expect(rules.contains(SecretPaths.pattern(h.root.path + "/.ssh") + "(/|$)"))
        #expect(rules.contains(SecretPaths.pattern(h.root.path + "/.npmrc") + "(/|$)"))
        #expect(rules.contains(SecretPaths.pattern(h.root.path + "/lotse-home/state") + "(/|$)"))
        #expect(rules.contains("[Ll][Oo][Gg][Ii][Nn] [Dd][Aa][Tt][Aa]"))
        #expect(rules.contains(#"(allow file-read-data (regex #"/("#))
        #expect(SecretPaths.pattern("/a.b/C\"x") == #"/[Aa]\.[Bb]/[Cc].[Xx]"#)
    }
}

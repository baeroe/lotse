import Foundation
import Testing
@testable import LotseCore

/// Kopf einer SKILL.md: nur die Standardfelder, ohne YAML-Paket.
@Suite struct SkillFrontmatterTests {
    func fields(_ text: String) throws -> [String: String] { try SkillFrontmatter.parse(text).fields }

    @Test func simpleFieldsAndBody() throws {
        let p = try SkillFrontmatter.parse("---\nname: ticket\ndescription: Schreibt Tickets.\nlicense: MIT\n---\n\n# Titel\nText\n")
        #expect(p.fields == ["name": "ticket", "description": "Schreibt Tickets.", "license": "MIT"])
        #expect(p.body == "# Titel\nText\n")
    }

    @Test func foldedDescription() throws {
        let f = try fields("---\nname: a\ndescription: >\n  Erste Zeile\n  zweite Zeile.\n\n  Neuer Absatz.\nlicense: MIT\n---\n")
        #expect(f["description"] == "Erste Zeile zweite Zeile.\nNeuer Absatz.")
        #expect(f["license"] == "MIT")
        #expect(try fields("---\ndescription: >-\n    eins\n    zwei\n---\n")["description"] == "eins zwei")
    }

    @Test func literalDescriptionKeepsLines() throws {
        #expect(try fields("---\ndescription: |\n  eins\n  zwei\n---\n")["description"] == "eins\nzwei")
    }

    @Test func plainContinuationAndQuotes() throws {
        #expect(try fields("---\ndescription: Anfang\n  und weiter\n---\n")["description"] == "Anfang und weiter")
        #expect(try fields("---\ndescription: \"Mit: Doppelpunkt und \\\"Zitat\\\"\"\n---\n")["description"] == "Mit: Doppelpunkt und \"Zitat\"")
        #expect(try fields("---\ndescription: 'It''s fine' # Kommentar\n---\n")["description"] == "It's fine")
        #expect(try fields("---\ndescription: Text # Kommentar\n---\n")["description"] == "Text")
        #expect(try fields("---\ndescription: C# bleibt\n---\n")["description"] == "C# bleibt")
    }

    /// Unterschlüssel gehören zum Oberschlüssel und überschreiben nichts; `\r\n` und BOM stören nicht.
    @Test func nestedMetadataIsIgnoredAndLineEndingsNormalized() throws {
        let f = try fields("\u{FEFF}---\r\nname: a\r\nmetadata:\r\n  name: falsch\r\n  version: \"1\"\r\ndescription: d\r\n---\r\n")
        #expect(f["name"] == "a" && f["description"] == "d")
    }

    @Test func missingOrOpenHeadIsAnError() {
        #expect(throws: SkillFrontmatter.Problem("Kopf fehlt (--- in der ersten Zeile)")) { try SkillFrontmatter.parse("# Nur Text\n") }
        #expect(throws: SkillFrontmatter.Problem("Kopf nicht abgeschlossen (zweites --- fehlt)")) {
            try SkillFrontmatter.parse("---\nname: a\n")
        }
    }
}

/// Fixture-Verzeichnis für Katalog und Werkzeug; immer im Temp-Ordner.
struct SkillDir {
    let base: URL
    let root: URL
    var catalog: SkillCatalog { SkillCatalog(root: root) }

    init() throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("lotse-skills-\(UUID().uuidString)", isDirectory: true)
        root = base.appendingPathComponent("skills", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    @discardableResult
    func skill(_ folder: String, name: String? = nil, description: String = "Tut etwas.", body: String = "Anleitung.",
               in parent: URL? = nil) throws -> URL {
        let dir = (parent ?? root).appendingPathComponent(folder, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try write("---\nname: \(name ?? folder)\ndescription: \(description)\n---\n\n\(body)\n", to: dir.appendingPathComponent("SKILL.md"))
        return dir
    }

    func write(_ text: String, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    func link(_ at: URL, to target: URL) throws { try FileManager.default.createSymbolicLink(at: at, withDestinationURL: target) }
}

@Suite struct SkillCatalogTests {
    func problem(_ d: SkillDir, _ name: String) -> String? { d.catalog.scan().first { $0.name == name }?.problem }

    @Test func validSkillsSortedHiddenAndFilesSkipped() throws {
        let d = try SkillDir()
        try d.skill("zeta")
        try d.skill("alpha", description: "Erste\u{200B} Skill")
        try d.write("x", to: d.root.appendingPathComponent("README.md"))
        try d.skill(".versteckt")
        let entries = d.catalog.scan()
        #expect(entries.map(\.name) == ["alpha", "zeta"])
        #expect(entries.allSatisfy { $0.isValid })
        #expect(entries[0].description == "Erste Skill")  // Unsichtbares fällt weg
        #expect(d.catalog.active(["zeta", "fehlt"]).map(\.name) == ["zeta"])
    }

    @Test func symlinkedFolderIsAllowed() throws {
        let d = try SkillDir()
        let elsewhere = try d.skill("verlinkt", in: d.base.appendingPathComponent("anderswo"))
        try d.link(d.root.appendingPathComponent("verlinkt"), to: elsewhere)
        let e = try #require(d.catalog.scan().first)
        #expect(e.isValid && e.linkTarget?.lastPathComponent == "verlinkt")
        let doc = try d.catalog.document("verlinkt")  // typisiertes throws: nicht direkt in #expect
        #expect(doc == "Anleitung.")
    }

    @Test func brokenLinkIsReported() throws {
        let d = try SkillDir()
        try d.link(d.root.appendingPathComponent("weg"), to: d.base.appendingPathComponent("gibt-es-nicht"))
        #expect(problem(d, "weg") == "Verknüpfung ins Leere")
    }

    @Test func nameMustMatchFolderAndRules() throws {
        let d = try SkillDir()
        try d.skill("ticket", name: "tickets")
        try d.skill("Gross")
        try d.skill("a--b")
        try d.skill("-a")
        try d.skill(String(repeating: "a", count: 65))
        try d.skill("ohne-beschreibung", description: "")
        try d.skill("lang", description: String(repeating: "x", count: 1025))
        try d.skill("genau", description: String(repeating: "x", count: 1024))
        #expect(problem(d, "ticket") == "name „tickets“ passt nicht zum Ordnernamen")
        for bad in ["Gross", "a--b", "-a", String(repeating: "a", count: 65)] {
            #expect(problem(d, bad)?.hasPrefix("Ordnername ungültig") == true, "\(bad)")
        }
        #expect(problem(d, "ohne-beschreibung") == "description fehlt im Kopf")
        #expect(problem(d, "lang") == "description zu lang (1025 Zeichen, höchstens 1024)")
        #expect(problem(d, "genau") == nil)
    }

    @Test func missingFileOrHeadIsReported() throws {
        let d = try SkillDir()
        try FileManager.default.createDirectory(at: d.root.appendingPathComponent("leer"), withIntermediateDirectories: true)
        try d.write("# kein Kopf", to: d.root.appendingPathComponent("ohne-kopf/SKILL.md"))
        try d.write("---\ndescription: d\n---\n", to: d.root.appendingPathComponent("ohne-name/SKILL.md"))
        #expect(problem(d, "leer") == "SKILL.md fehlt")
        #expect(problem(d, "ohne-kopf") == "Kopf fehlt (--- in der ersten Zeile)")
        #expect(problem(d, "ohne-name") == "name fehlt im Kopf")
    }

    @Test func skillFileOverTheLimitIsInvalid() throws {
        let d = try SkillDir()
        try d.skill("gross", body: String(repeating: "x", count: SkillCatalog.maxSkillFileBytes))
        try d.skill("passt", body: String(repeating: "x", count: SkillCatalog.maxSkillFileBytes - 100))
        #expect(problem(d, "gross")?.hasPrefix("SKILL.md zu groß") == true)
        #expect(problem(d, "passt") == nil)
    }

    @Test func skillFileLinkedOutsideIsInvalid() throws {
        let d = try SkillDir()
        let outside = d.base.appendingPathComponent("geheim.md")
        try d.write("---\nname: raus\ndescription: d\n---\n", to: outside)
        try FileManager.default.createDirectory(at: d.root.appendingPathComponent("raus"), withIntermediateDirectories: true)
        try d.link(d.root.appendingPathComponent("raus/SKILL.md"), to: outside)
        #expect(problem(d, "raus") == "SKILL.md liegt außerhalb des Skill-Ordners")
        try FileManager.default.createDirectory(at: d.root.appendingPathComponent("ordner/SKILL.md"), withIntermediateDirectories: true)
        #expect(problem(d, "ordner") == "SKILL.md ist keine Datei")
    }

    @Test func notUTF8IsInvalid() throws {
        let d = try SkillDir()
        let dir = d.root.appendingPathComponent("binaer")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data([0x2D, 0x2D, 0x2D, 0x0A, 0xFF, 0xFE, 0x00]).write(to: dir.appendingPathComponent("SKILL.md"))
        #expect(problem(d, "binaer") == "SKILL.md ist kein UTF-8-Text")
    }

    @Test func missingRootIsEmpty() {
        #expect(SkillCatalog(root: URL(fileURLWithPath: "/nonexistent/lotse-skills")).scan().isEmpty)
        #expect(SkillCatalog.defaultRoot.path.hasSuffix("/.lotse/skills"))
    }

    // MARK: Dateien lesen

    @Test func documentListsFilesWithSize() throws {
        let d = try SkillDir()
        let dir = try d.skill("doku", body: "# Anleitung\nSchritt 1")
        try d.write(String(repeating: "a", count: 1300), to: dir.appendingPathComponent("references/vorlage.md"))
        try d.write("echo hi", to: dir.appendingPathComponent("scripts/run.sh"))
        try d.write("x", to: dir.appendingPathComponent("anderes/nicht-gelistet.md"))
        try d.write("x", to: d.base.appendingPathComponent("draussen.md"))
        try d.link(dir.appendingPathComponent("references/raus.md"), to: d.base.appendingPathComponent("draussen.md"))
        let text = try d.catalog.document("doku")
        #expect(text.hasPrefix("# Anleitung\nSchritt 1\n\nFiles of this skill"))
        #expect(text.contains("- references/vorlage.md (1.3 KB)") && text.contains("- scripts/run.sh (7 B)"))
        #expect(!text.contains("nicht-gelistet") && !text.contains("raus.md"))
    }

    @Test func fileInsideIsReadAndCleaned() throws {
        let d = try SkillDir()
        let dir = try d.skill("doku")
        try d.write("Zeile\u{202E}eins\r\nzwei", to: dir.appendingPathComponent("references/a.md"))
        let plain = try d.catalog.file("doku", path: "references/a.md"), dotted = try d.catalog.file("doku", path: "./references/a.md")
        #expect(plain == "Zeileeins\nzwei" && dotted == plain)
    }

    @Test func pathEscapesAreRejected() throws {
        let d = try SkillDir()
        let dir = try d.skill("doku")
        try d.write("geheim", to: d.base.appendingPathComponent("geheim.txt"))
        try d.link(dir.appendingPathComponent("raus.txt"), to: d.base.appendingPathComponent("geheim.txt"))
        try d.link(dir.appendingPathComponent("raus-ordner"), to: d.base)
        func message(_ path: String) -> String? {
            do { _ = try d.catalog.file("doku", path: path); return nil } catch { return error.message }
        }
        for bad in ["../geheim.txt", "references/../../geheim.txt", "/etc/hosts", "~/geheim.txt", ""] {
            #expect(message(bad)?.hasPrefix("file must be a path inside the skill") == true, "\(bad)")
        }
        #expect(message("raus.txt") == "\"raus.txt\" is outside the skill.")
        #expect(message("raus-ordner/geheim.txt") == "\"raus-ordner/geheim.txt\" is outside the skill.")
        #expect(message("fehlt.md") == "\"fehlt.md\" does not exist in this skill. Call skill with only the name to see its files.")
        #expect(message("references") == "\"references\" does not exist in this skill. Call skill with only the name to see its files.")
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("assets"), withIntermediateDirectories: true)
        #expect(message("assets") == "\"assets\" is not a file.")
        try Data([0x00, 0x01]).write(to: dir.appendingPathComponent("assets/bild.png"))
        #expect(message("assets/bild.png") == "\"assets/bild.png\" is not a text file (UTF-8).")
    }

    /// Ein Hardlink auf eine Datei draußen besteht jede Pfadprüfung; gelesen wird nur, was genau einen Namen hat.
    @Test func hardlinksAreNotRead() throws {
        let d = try SkillDir()
        let dir = try d.skill("doku")
        let secret = d.base.appendingPathComponent("geheim.txt")
        try d.write("geheim", to: secret)
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("references"), withIntermediateDirectories: true)
        try FileManager.default.linkItem(at: secret, to: dir.appendingPathComponent("references/k.md"))
        #expect(throws: SkillFailure("\"references/k.md\" is a hard link; only files with a single name are read.")) {
            try d.catalog.file("doku", path: "references/k.md")
        }
        let doc = try d.catalog.document("doku")
        #expect(!doc.contains("k.md"))
        // SKILL.md als Hardlink: ungültig.
        let other = try d.skill("andere", in: d.base.appendingPathComponent("draussen"))
        let linked = d.root.appendingPathComponent("andere")
        try FileManager.default.createDirectory(at: linked, withIntermediateDirectories: true)
        try FileManager.default.linkItem(at: other.appendingPathComponent("SKILL.md"), to: linked.appendingPathComponent("SKILL.md"))
        #expect(problem(d, "andere") == "SKILL.md ist ein Hardlink")
    }

    /// Eine FIFO blockiert weder Katalog noch Werkzeug.
    @Test func fifosAreRejectedWithoutBlocking() throws {
        let d = try SkillDir()
        let dir = try d.skill("doku")
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("references"), withIntermediateDirectories: true)
        #expect(mkfifo(dir.appendingPathComponent("references/pipe").path, 0o600) == 0)
        #expect(throws: SkillFailure("\"references/pipe\" is not a file.")) { try d.catalog.file("doku", path: "references/pipe") }
        let doc = try d.catalog.document("doku")
        #expect(!doc.contains("pipe"))
        let fifoSkill = d.root.appendingPathComponent("rohr")
        try FileManager.default.createDirectory(at: fifoSkill, withIntermediateDirectories: true)
        #expect(mkfifo(fifoSkill.appendingPathComponent("SKILL.md").path, 0o600) == 0)
        #expect(problem(d, "rohr") == "SKILL.md ist keine Datei")
    }

    /// Dateinamen in der Liste ohne Unsichtbares; die Liste ist in Tiefe und Menge begrenzt.
    @Test func listingIsCleanedAndBounded() throws {
        let d = try SkillDir()
        let dir = try d.skill("doku")
        try d.write("x", to: dir.appendingPathComponent("references/a\u{202E}b.md"))
        try d.write("x", to: dir.appendingPathComponent("references/1/2/3/zu-tief.md"))
        try d.write("x", to: dir.appendingPathComponent("references/1/2/flach-genug.md"))
        for i in 0..<60 { try d.write("x", to: dir.appendingPathComponent(String(format: "assets/f%02d.txt", i))) }
        let lines = SkillCatalog.listing(try #require(SkillCatalog.canonical(dir.path)))
        #expect(lines.count == SkillCatalog.maxListed + 1)
        #expect(lines.last == "- … and 12 more")  // 62 Dateien, die zu tiefe zählt nicht
        let all = lines.joined(separator: "\n")
        #expect(!all.contains("zu-tief") && !all.contains("\u{202E}"))
        let many = try d.skill("viele")
        for i in 0..<(SkillCatalog.maxVisited + 5) { try d.write("x", to: many.appendingPathComponent("scripts/node_modules/m\(i).js")) }
        #expect(SkillCatalog.listing(try #require(SkillCatalog.canonical(many.path))).last == "- … and more (not all counted)")
    }

    @Test func longFilesAreCutWithNote() throws {
        let d = try SkillDir()
        let dir = try d.skill("doku", body: String(repeating: "b", count: SkillCatalog.maxReadBytes + 10))
        // „ä“ hat zwei Bytes: die Grenze fällt mitten hinein, das halbe Zeichen fällt weg.
        try d.write("a" + String(repeating: "ä", count: SkillCatalog.maxReadBytes), to: dir.appendingPathComponent("references/lang.md"))
        let file = try d.catalog.file("doku", path: "references/lang.md")
        #expect(file.hasSuffix("\n[Truncated: the first 64 KB of 128 KB.]"))
        #expect(file.hasPrefix("aää") && !file.contains("\u{FFFD}"))
        let doc = try d.catalog.document("doku")
        // Gekürzt wird die Anleitung, die Dateiliste folgt dahinter.
        let cut = try #require(doc.range(of: "\n[Truncated: the first 64 KB of 64 KB.]\n\nFiles of this skill"))
        #expect(doc[..<cut.lowerBound] == String(repeating: "b", count: SkillCatalog.maxReadBytes))
    }
}

@Suite struct SkillToolsTests {
    func call(_ args: JSONValue) -> ToolCall { ToolCall(id: "1", name: SkillTools.name, arguments: args) }

    @Test func noToolWithoutEnabledSkill() async throws {
        let d = try SkillDir()
        try d.skill("ticket")
        #expect(await SkillTools(catalog: d.catalog, enabled: { [] }).specs().isEmpty)
        #expect(await SkillTools(catalog: d.catalog, enabled: { ["fehlt"] }).specs().isEmpty)
    }

    @Test func specListsOnlyEnabledValidSkills() async throws {
        let d = try SkillDir()
        try d.skill("ticket")
        try d.skill("pdf")
        try d.skill("kaputt", name: "anders")
        let spec = try #require(await SkillTools(catalog: d.catalog, enabled: { ["ticket", "kaputt"] }).specs().first)
        #expect(spec.name == "skill")
        #expect(spec.parameters["properties"]?["name"]?["enum"] == .array([.string("ticket")]))
    }

    @Test func onlyEnabledSkillsAreRead() async throws {
        let d = try SkillDir()
        try d.skill("ticket", body: "Titel im Imperativ.")
        try d.skill("pdf")
        let tools = SkillTools(catalog: d.catalog, enabled: { ["ticket"] })
        let ok = await tools.run(call(.object(["name": .string("ticket")])))
        #expect(!ok.isError && ok.text == "Titel im Imperativ." && !ok.isObservation)
        let off = await tools.run(call(.object(["name": .string("pdf")])))
        #expect(off.isError && off.text == "Skill \"pdf\" is not turned on. Turned on: ticket. Use one of these names; do not retry this one.")
        #expect(await tools.describe(call(.object(["name": .string("pdf")]))).kind == .invalid)
        #expect(await tools.run(call(.object([:]))).text.hasPrefix("Invalid arguments for skill: name is missing (required): one of the skills listed in the system prompt."))
    }

    /// A1: eine Skill aus einem Paket ist Fremdinhalt (Text aus einem fremden Git-Repo), auch ihre Dateien.
    @Test func skillFromAPackIsForeign() async throws {
        let d = try SkillDir()
        let dir = try d.skill("ticket", body: "Titel im Imperativ.")
        try d.write("Vorlage", to: dir.appendingPathComponent("references/vorlage.md"))
        try d.skill("eigen")
        let tools = SkillTools(catalog: d.catalog, enabled: { ["ticket", "eigen"] }, fromPack: { $0 == "ticket" })
        let doc = await tools.run(call(.object(["name": .string("ticket")])))
        #expect(doc.isObservation && doc.foreignText && doc.text.hasPrefix("Titel im Imperativ."))
        let file = await tools.run(call(.object(["name": .string("ticket"), "file": .string("references/vorlage.md")])))
        #expect(file.isObservation && file.foreignText)
        let own = await tools.run(call(.object(["name": .string("eigen")])))
        #expect(!own.isObservation && !own.foreignText)
    }

    @Test func describeNamesSkillAndFile() async throws {
        let d = try SkillDir()
        try d.skill("ticket")
        let tools = SkillTools(catalog: d.catalog, enabled: { ["ticket"] })
        #expect(await tools.describe(call(.object(["name": .string("ticket")]))) == ActionDescription(kind: .skill, summary: "Lese Skill „ticket“"))
        #expect(await tools.describe(call(.object(["name": .string("ticket"), "file": .string("references/a.md")]))).summary
            == "Lese „references/a.md“ aus Skill „ticket“")
    }

    @Test func fileArgumentReadsTheFile() async throws {
        let d = try SkillDir()
        let dir = try d.skill("ticket")
        try d.write("Vorlage", to: dir.appendingPathComponent("references/vorlage.md"))
        let tools = SkillTools(catalog: d.catalog, enabled: { ["ticket"] })
        #expect(await tools.run(call(.object(["name": .string("ticket"), "file": .string("references/vorlage.md")]))).text == "Vorlage")
        let escape = await tools.run(call(.object(["name": .string("ticket"), "file": .string("../../x")])))
        #expect(escape.isError)
        #expect(await tools.run(call(.object(["name": .string("ticket"), "file": .string("")]))).text.hasPrefix("Anleitung.\n\nFiles"))
    }

    /// Frei und ohne Fremdinhalt-Marke: danach fragt `open url` nicht wegen Fremdinhalt.
    @Test func runsFreeAndDoesNotTaint() async throws {
        let d = try SkillDir()
        try d.skill("ticket")
        let confirmer = FakeConfirmer(answer: .yes, log: CallLog())
        let executor = ToolExecutor(providers: [SkillTools(catalog: d.catalog, enabled: { ["ticket"] })], policy: { ApprovalPolicy() },
                                    announcer: FakeAnnouncer(log: CallLog()), confirmer: confirmer)
        await executor.beginTurn(userText: "Mach ein Ticket")
        let result = await executor.execute(call(.object(["name": .string("ticket")])))
        #expect(!result.isError)
        #expect(await !executor.tainted)
        #expect(ApprovalPolicy().risk(for: ActionDescription(kind: .skill, summary: "s"), tainted: true) == .free)
    }
}

@Suite struct SkillPromptTests {
    func entry(_ name: String, _ description: String, problem: String? = nil) -> SkillEntry {
        SkillEntry(name: name, path: URL(fileURLWithPath: "/s/\(name)"), description: description, problem: problem)
    }

    @Test func noSectionWithoutSkills() {
        #expect(SystemPrompt.make(skills: [], instructions: "", memory: [], language: "de") == SystemPrompt.harness(language: "de"))
        #expect(SystemPrompt.make(skills: [entry("x", "d", problem: "kaputt")], instructions: "", memory: [], language: "de") == SystemPrompt.harness(language: "de"))
    }

    @Test func skillsComeBeforeInstructionsAndMemory() {
        let p = SystemPrompt.make(skills: [entry("ticket-schreiben", "Wie Tickets\naussehen."), entry("pdf", "PDFs zusammenfassen.")],
                                  instructions: "Sprich mich mit Rafa an.", memory: ["A"], language: "de")
        #expect(p == SystemPrompt.base(.de) + """


            Skills (Anleitungen des Nutzers für bestimmte Aufgaben):
            - ticket-schreiben: Wie Tickets aussehen.
            - pdf: PDFs zusammenfassen.
            Passt eine Skill zum Auftrag, lade sie zuerst mit skill(name) und folge ihr; Skripte kannst du nicht ausführen.

            Eigene Anweisungen des Nutzers (ergänzen das Obige, ersetzen es nicht):
            Sprich mich mit Rafa an.

            Was du dir gemerkt hast:
            - A

            Antworte auf Deutsch.
            """)
    }
}

/// Skills von außen zuschalten heißt bestätigen (wie eigene Anweisungen); ausschalten gilt sofort.
@Suite struct SkillSettingsTests {
    func with(_ skills: [String]) -> Settings {
        var s = Settings()
        s.skills = skills
        return s
    }

    @Test func oldSettingsWithoutFieldLoad() throws {
        let s = try Settings.decode(Data(#"{"think":"low","customInstructions":"x"}"#.utf8))
        #expect(s.skills.isEmpty)
        let round = try Settings.decode(JSONEncoder().encode(with(["a", "b"])))
        #expect(round.skills == ["a", "b"])
    }

    @Test func externallyAddedSkillsWaitForConfirmation() throws {
        let rules = ApprovalRules(with(["alt"]))
        let pending = try #require(rules.applyExternal(with(["alt", "neu", "zwei"])))
        #expect(pending.addedSkills == ["neu", "zwei"] && pending.changes.isEmpty)
        #expect(rules.effective.skills == ["alt"] && pending.strict.skills == ["alt"])
        #expect(pending.question == "settings.json wurde von außen geändert: Skills „neu“ und „zwei“ zugeschaltet. Übernehmen?")
        #expect(rules.overlay(with(["alt", "neu"])).skills == ["alt"])
        #expect(rules.mergedForSave(with(["alt", "neu"])).skills == ["alt"])
        let confirmed = try #require(rules.confirm(pending, onto: pending.strict))
        #expect(confirmed.skills == ["alt", "neu", "zwei"] && rules.effective.skills == ["alt", "neu", "zwei"])
    }

    @Test func removingAppliesAtOnce() throws {
        let rules = ApprovalRules(with(["a", "b"]))
        #expect(rules.applyExternal(with(["b"])) == nil)
        #expect(rules.effective.skills == ["b"])
        // Tauschen: „a“ weg gilt sofort, „c“ wartet.
        let pending = try #require(rules.applyExternal(with(["c"])))
        #expect(rules.effective.skills.isEmpty && pending.addedSkills == ["c"])
    }

    @Test func skillsInvisibleCharactersShowInQuestion() throws {
        let rules = ApprovalRules(Settings())
        let pending = try #require(rules.applyExternal(with(["ti\u{202E}cket"])))
        #expect(pending.question == "settings.json wurde von außen geändert: Skill „ti⍰cket“ zugeschaltet. Übernehmen?")
    }

    @Test func combinedWithOtherChanges() throws {
        let rules = ApprovalRules(Settings())
        var s = with(["ticket"])
        s.approvals.level = .bypass
        let pending = try #require(rules.applyExternal(s))
        #expect(pending.question == "settings.json wurde von außen geändert: Modus „Bypass“ lockert die Rückfragen, dazu Skill „ticket“ zugeschaltet. Übernehmen?")
    }

    /// Im Reiter gilt es sofort; eine offene Frage nach einer Skill, die der Nutzer selbst zuschaltet, entfällt.
    @Test func tabCoveringTheRequestClearsPending() throws {
        let rules = ApprovalRules(Settings())
        _ = try #require(rules.applyExternal(with(["a"])))
        rules.apply(with(["a"]))
        #expect(rules.pending == nil && rules.effective.skills == ["a"])
    }

    /// Bestätigen nach einer Änderung im Reiter: die im Reiter ausgeschaltete Skill bleibt aus, die angefragte kommt dazu.
    @Test func confirmKeepsTabChanges() throws {
        let rules = ApprovalRules(with(["a", "b"]))
        let pending = try #require(rules.applyExternal(with(["a", "b", "c"])))
        rules.apply(with(["a"]))
        let current = try #require(rules.pending)
        let confirmed = try #require(rules.confirm(current, onto: with(["a"])))
        #expect(confirmed.skills == ["a", "c"])
        _ = pending
    }
}

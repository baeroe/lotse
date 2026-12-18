import Foundation

/// `Lotse pack …` (V2 Aufgabe 11): Befehle ohne Oberfläche am selben Binary wie `--mcp`. Ausgabe knapp und englisch.
public enum PackCommand {
    public struct Output: Equatable, Sendable {
        public var code: Int32
        public var stdout: String
        public var stderr: String
    }

    public static let usage = """
        Usage: Lotse pack <command>
          install <source>   github:user/repo[/path][@ref], https://….git[#path][@ref], file://…, or a local git repository
          link <folder>      use a pack folder in place (development): tools and skills are linked, not copied
          update [<name>]    fetch the newest commit (of the ref it was installed with) for one or all packs
          uninstall <name>   remove a pack's unchanged parts and its checkout (takes effect immediately)
          list               installed packs with source, commit and state
        Nothing from a pack runs until you confirm it in Lotse (window "Approve Changes").
        """

    static let confirmHint = "Nothing from this pack runs until you confirm it in Lotse (window \"Approve Changes\")."

    /// `arguments`: alles nach `pack`.
    public static func run(_ arguments: [String], manager: PackManager, cwd: URL) -> Output {
        func fail(_ message: String) -> Output { Output(code: 1, stdout: "", stderr: "error: \(message)\n") }
        func usage(_ why: String? = nil) -> Output { Output(code: 2, stdout: "", stderr: (why.map { "\($0)\n" } ?? "") + Self.usage + "\n") }
        guard let command = arguments.first else { return usage() }
        let rest = Array(arguments.dropFirst())
        do throws(HomeEditor.Failure) {
            switch command {
            case "install":
                guard rest.count == 1 else { return usage("install needs exactly one source.") }
                let report = try manager.install(rest[0], cwd: cwd)
                return Output(code: 0, stdout: text(report, manager: manager, verb: "Installed") + confirmHint + "\n", stderr: "")
            case "link":
                guard rest.count == 1 else { return usage("link needs exactly one folder.") }
                let report = try manager.link(rest[0], cwd: cwd)
                return Output(code: 0, stdout: text(report, manager: manager, verb: "Linked") + confirmHint + "\n", stderr: "")
            case "update":
                guard rest.count <= 1 else { return usage("update takes at most one pack name.") }
                let results = try manager.update(rest.first)
                if results.isEmpty { return Output(code: 0, stdout: "No packs installed.\n", stderr: "") }
                var out = "", err = "", failed = false, changed = false
                for (name, result) in results {
                    switch result {
                    case .success(let r) where r.upToDate:
                        out += "\(name): up to date (\(r.commit.map { String($0.prefix(7)) } ?? "linked"))\n"
                    case .success(let r):
                        changed = true
                        let move = r.commit.map { c in (r.previousCommit.map { String($0.prefix(7)) + " → " } ?? "") + String(c.prefix(7)) } ?? "re-read"
                        out += "\(name): \(move)\n" + partLines(r, manager: manager)
                    case .failure(let e):
                        failed = true
                        err += "error: \(name): \(e.message)\n"
                    }
                }
                if changed { out += "Changes wait for your confirmation in Lotse (window \"Approve Changes\").\n" }
                return Output(code: failed ? 1 : 0, stdout: out, stderr: err)
            case "uninstall", "remove":
                guard rest.count == 1 else { return usage("uninstall needs exactly one pack name.") }
                let report = try manager.uninstall(rest[0])
                return Output(code: 0, stdout: "Removed \(report.name).\n" + partLines(report, manager: nil), stderr: "")
            case "list":
                guard rest.isEmpty else { return usage("list takes no arguments.") }
                let packs = try manager.list()
                if packs.isEmpty { return Output(code: 0, stdout: "No packs installed.\n", stderr: "") }
                var out = ""
                for p in packs {
                    out += "\(p.name) \(p.record.version)  \(p.record.origin)\n"
                    for part in p.parts {
                        out += "  \(part.kind.label) \(part.name): \(stateText(part.state))\(part.modified ? ", changed since install" : "")\n"
                    }
                }
                return Output(code: 0, stdout: out, stderr: "")
            case "help", "-h", "--help":
                return Output(code: 0, stdout: Self.usage + "\n", stderr: "")
            default:
                return usage("Unknown command \"\(ForeignText.line(command, limit: 40))\".")
            }
        } catch {
            return fail(error.message)
        }
    }

    static func stateText(_ state: PackManager.PartState) -> String {
        switch state {
        case .active: "active"
        case .waiting: "waiting for confirmation in Lotse"
        case .invalid: "invalid"
        case .missing: "missing"
        }
    }

    static func text(_ r: PackManager.Report, manager: PackManager, verb: String) -> String {
        "\(verb) \(r.name) \(r.version) from \(r.origin)\n" + partLines(r, manager: manager)
    }

    /// Je Teil eine Zeile; mit `manager` dazu der Zustand im bestätigten Stand.
    static func partLines(_ r: PackManager.Report, manager: PackManager?) -> String {
        let states = Dictionary((manager.flatMap { try? $0.list().first { $0.name == r.name }?.parts } ?? []).map { ("\($0.kind)/\($0.name)", $0.state) },
                                uniquingKeysWith: { a, _ in a })
        var out = ""
        for p in r.parts {
            var line = "  \(p.kind.label) \(p.name): "
            switch p.action {
            case .installed: line += "installed"
            case .updated: line += "updated"
            case .unchanged: line += "unchanged"
            case .linked: line += "linked"
            case .removed: line += "removed"
            case .gone: line += "already gone"
            case .kept(let why): line += "kept (\(why))"
            }
            if let state = states["\(p.kind)/\(p.name)"], [.installed, .updated, .linked, .unchanged].contains(p.action) {
                line += ", " + stateText(state)
            }
            out += line + "\n"
        }
        out += r.warnings.map { "Warning: \($0.message)\n" }.joined()
        return out
    }
}

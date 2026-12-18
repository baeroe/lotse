import Foundation

/// Werkzeug `skill` (Sprachassistent-Design, Skills): `skill(name)` liefert die SKILL.md einer eingeschalteten Skill ohne Kopf,
/// mit der Liste ihrer Dateien; `skill(name, file)` eine Textdatei daraus. Nur eingeschaltete Skills, nichts wird ausgeführt.
/// Frei. Eigene Skills sind kein Fremdinhalt (wie eigene Anweisungen); Skills aus Paketen schon (`fromPack`, Freiheit-Design
/// A1: Text aus einem fremden Git-Repo), ihr Ergebnis wird markiert und gerahmt. Der Text ist immer bereinigt. Ohne
/// eingeschaltete Skill gibt es das Werkzeug nicht.
public struct SkillTools: ToolProvider {
    public static let name = "skill"
    private let catalog: SkillCatalog
    private let enabled: @Sendable () async -> [String]
    private let fromPack: @Sendable (String) async -> Bool

    /// `enabled`: die eingeschalteten Namen (wirksamer Stand der Einstellungen). `fromPack`: gehört die Skill einem Paket
    /// (`packs.lock.json`)?
    public init(catalog: SkillCatalog, enabled: @escaping @Sendable () async -> [String],
                fromPack: @escaping @Sendable (String) async -> Bool = { _ in false }) {
        self.catalog = catalog
        self.enabled = enabled
        self.fromPack = fromPack
    }

    public func specs() async -> [ToolSpec] {
        let names = catalog.active(await enabled()).map(\.name)
        guard !names.isEmpty else { return [] }
        return [
            ToolSpec(
                name: Self.name,
                description: "Loads a skill (a guide from the user): without file its guide with a list of its files, with file one of these files.",
                parameters: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "name": .object(["type": .string("string"), "enum": .array(names.map(JSONValue.string)),
                                         "description": .string("Name of the skill")]),
                        "file": .object(["type": .string("string"),
                                         "description": .string("Optional: path of a file of the skill, e.g. references/template.md")]),
                    ]),
                    "required": .array([.string("name")]),
                ]),
                readOnly: true),
        ]
    }

    public func describe(_ call: ToolCall) async -> ActionDescription {
        switch await request(call) {
        case .failure(let f): ActionDescription(kind: .invalid, summary: f.message)
        case .success(let (name, file)):
            ActionDescription(kind: .skill, summary: file.map { L("Lese „%@“ aus Skill „%@“", ForeignText.line($0, limit: 40), name) } ?? L("Lese Skill „%@“", name))
        }
    }

    public func run(_ call: ToolCall) async -> ToolResult {
        do {
            switch await request(call) {
            case .failure(let f): return .error(f.message)
            case .success(let (name, file)):
                let text = try file.map { try catalog.file(name, path: $0) } ?? catalog.document(name)
                let foreign = await fromPack(name)
                return .ok(text, observation: foreign, foreignText: foreign)
            }
        } catch let f as SkillFailure {
            return .error(f.message)
        } catch {
            return .error("Not readable.")
        }
    }

    /// Name einer eingeschalteten, gültigen Skill und die Datei (leer = keine).
    private func request(_ call: ToolCall) async -> Result<(String, String?), SkillFailure> {
        guard let name = call.arguments["name"]?.stringValue?.trimmingCharacters(in: .whitespaces), !name.isEmpty else {
            return .failure(SkillFailure(ToolError.invalidArguments(Self.name, [.missing("name", "one of the skills listed in the system prompt")])))
        }
        let names = catalog.active(await enabled()).map(\.name)
        guard names.contains(name) else {
            let list = names.isEmpty ? "none" : names.joined(separator: ", ")
            return .failure(SkillFailure("Skill \"\(ForeignText.line(name, limit: 64))\" is not turned on. Turned on: \(list). Use one of these names; do not retry this one."))
        }
        let file = call.arguments["file"]?.stringValue?.trimmingCharacters(in: .whitespaces)
        return .success((name, file?.isEmpty == false ? file : nil))
    }
}

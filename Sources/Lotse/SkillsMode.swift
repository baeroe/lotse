import Foundation
import LotseCore

extension Modes {
    /// `skills` als erstes Argument: die mitgelieferten Agent Skills ausgeben (`SkillsCommand`), ohne Oberfläche, Ausgabe englisch.
    static func isSkillsCommand(_ arguments: [String]) -> Bool { arguments.dropFirst().first == "skills" }

    static func runSkillsCommand(_ arguments: [String]) -> Never {
        L10n.language = .en
        let root = SkillsCommand.bundledRoot(resources: Bundle.main.resourceURL,
                                             executable: URL(fileURLWithPath: CommandLine.arguments[0]))
        let out = SkillsCommand.run(Array(arguments.dropFirst(2)), root: root)
        FileHandle.standardOutput.write(Data(out.stdout.utf8))
        FileHandle.standardError.write(Data(out.stderr.utf8))
        exit(out.code)
    }
}

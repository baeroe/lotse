import Foundation

/// Marke „dieses Zuhause wurde schon einmal eingerichtet“ außerhalb seiner Dateien (App: Schlüsselbund). Dateien allein lassen
/// sich nachstellen (`.migrating`-Marke plus gelöschtes `state/`, neu hingelegter alter Ordner); die Marke nicht.
public protocol HomeMarking: Sendable {
    /// Wirft, wenn sich das nicht feststellen lässt (Schlüsselbund gesperrt o. Ä.).
    func isMarked(_ home: LotseHome) throws -> Bool
    func mark(_ home: LotseHome) throws
}

/// Start von `LotseHome`: Umzug, dann bestätigten Stand laden (Toolkit-Design, „Bestätigter Stand“).
public enum HomeSetup {
    /// Woraus der Umzug liest: `~/.config/lotse` nur für das Standard-Zuhause `~/.lotse`. Zeigt `LOTSE_HOME` woandershin
    /// (Probe, Prüfstand, zweites Profil), zieht nichts um: sonst wanderte die echte Konfiguration in die Probe.
    public static func migrationSource(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL? {
        LotseHome.resolve(environment: environment, home: home) == LotseHome.resolve(environment: [:], home: home)
            ? LotseHome.legacyDirectory(home: home) : nil
    }

    /// Gilt alles Vorhandene als bestätigt? Nur beim allerersten Start für dieses Zuhause: dieser Start ist umgezogen oder es
    /// gab das Zuhause vorher nicht, und die Marke fehlt. Die Marke wird vorher gesetzt (bei jedem Start ohne Marke, auch wenn
    /// sonst nichts bestätigt wird); lässt sie sich nicht lesen oder setzen, gilt nichts als bestätigt.
    public static func approvesExisting(home: LotseHome, existedBefore: Bool, migration: HomeMigration.Result,
                                        marker: any HomeMarking) -> Bool {
        let migrated = switch migration {
        case .moved, .resumed: true
        case .nothing, .bothExist, .failed: false
        }
        do {
            guard try !marker.isMarked(home) else { return false }
            try marker.mark(home)
        } catch {
            return false
        }
        return migrated || !existedBefore
    }

    /// Auch beim allerersten Start nicht von selbst bestätigt: Skript-Tools sind ausführbarer Code, den jemand vor diesem Start
    /// hingelegt haben kann (von Hand, ein Agent über `Lotse --mcp`, ein Restore). Sie warten wie jedes neue Tool.
    public static let neverApprovedAtFirstStart: Set<ApprovalKind> = [.tool]

    public struct Outcome: Equatable, Sendable {
        public let migration: HomeMigration.Result
        public let loaded: ApprovedState.LoadResult
    }

    /// Umziehen (aus `legacy`, nil: nicht), entscheiden, laden, nachziehen. Dateizugriffe und Hashen: nicht auf dem Main Actor.
    public static func prepare(_ approved: ApprovedState, legacy: URL?, marker: any HomeMarking) -> Outcome {
        let home = approved.home
        var st = stat()
        let existed = lstat(home.root.path, &st) == 0 // auch eine Verknüpfung ins Leere zählt als vorhanden
        let migration = legacy.map { HomeMigration.run(home: home, legacy: $0) } ?? .nothing
        let approve = approvesExisting(home: home, existedBefore: existed, migration: migration, marker: marker)
        let loaded = approved.load(approveExisting: approve, except: neverApprovedAtFirstStart)
        approved.settle()
        return Outcome(migration: migration, loaded: loaded)
    }
}

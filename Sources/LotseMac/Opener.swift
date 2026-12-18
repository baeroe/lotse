import AppKit
import LotseCore

/// Öffnet Apps und Adressen für das Werkzeug `open`.
public nonisolated struct Opener: Opening {
    public init() {}

    static let appFolders: [URL] = ["/Applications", "/Applications/Utilities", "/System/Applications",
                                    "/System/Applications/Utilities"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        + [FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true)]

    /// Erster Ordner gewinnt. Bewusst ohne Spotlight: das fände auch eine gleichnamige App in Downloads.
    static func appURL(named name: String, in folders: [URL]) -> URL? {
        folders.map { $0.appendingPathComponent(name + ".app", isDirectory: true) }
            .first { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// Apps in den Ordnern (erster Ordner gewinnt bei gleichem Namen), mit angezeigtem Namen als zweitem Namen („Notizen“).
    /// Nicht in Unterordner hinein (Utilities stehen schon als eigener Ordner in der Liste).
    static func installed(in folders: [URL]) -> [AppCandidate] {
        var seen = Set<String>()
        var out: [AppCandidate] = []
        for folder in folders {
            let items = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
            for url in items.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) where url.pathExtension == "app" {
                let name = url.deletingPathExtension().lastPathComponent
                guard seen.insert(name).inserted else { continue }
                var shown = FileManager.default.displayName(atPath: url.path)
                if shown.hasSuffix(".app") { shown = String(shown.dropLast(4)) }
                out.append(AppCandidate(name: name, aliases: shown == name ? [] : [shown]))
            }
        }
        return out
    }

    /// Laufende Apps (auch solche außerhalb der Programmordner) und installierte.
    public func resolve(app name: String) async -> AppResolution {
        guard OpenTools.isValidAppName(name) else { return .notFound(suggestions: []) }
        let running = await Self.runningNames()
        let installed = Self.installed(in: Self.appFolders)
        let known = Set(installed.map(\.name))
        return AppNameMatch.resolve(name, among: installed + running.filter { !known.contains($0) }.map { AppCandidate(name: $0) })
    }

    @MainActor
    private static func runningNames() -> [String] {
        NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }.compactMap(\.localizedName)
    }

    /// Eine laufende App kommt nach vorn, sonst startet sie aus den bekannten Programmordnern.
    public func open(app name: String) async throws {
        guard OpenTools.isValidAppName(name) else { throw CapabilityError.failed("Invalid app name.") }
        if await Self.activateRunning(name) { return }
        guard let url = Self.appURL(named: name, in: Self.appFolders) else { throw CapabilityError.failed("App \"\(ForeignText.line(name))\" not found.") }
        _ = try await NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }

    @MainActor
    private static func activateRunning(_ name: String) -> Bool {
        guard let running = NSWorkspace.shared.runningApplications.first(where: {
            $0.localizedName?.compare(name, options: .caseInsensitive) == .orderedSame
        }) else { return false }
        running.activate()
        return true
    }

    /// Ausdrücklich im Standardbrowser, damit kein universeller Link die Adresse an eine andere App gibt.
    public func open(url: URL) async throws {
        guard let browser = NSWorkspace.shared.urlForApplication(toOpen: url) else {
            throw CapabilityError.failed("No default browser found.")
        }
        _ = try await NSWorkspace.shared.open([url], withApplicationAt: browser, configuration: NSWorkspace.OpenConfiguration())
    }
}

import Foundation
import os

/// Gemeinsame Sperre für alle, die mcp.json lesen, ändern und schreiben: die App (Reiter MCP-Server, „Ja, immer“, Verwerfen,
/// leere Datei anlegen) und der Lotse-MCP-Server (`Lotse --mcp`, eigener Prozess). Ohne sie gewinnt, wer zuletzt schreibt, und
/// die Änderung des anderen ist still weg. `flock` auf `.mcp.json.lock` neben der Datei (nicht in `state/`, das der Server nie
/// schreibt); beratend, also nur wirksam, weil alle Schreiber sie nehmen. Lässt sich die Sperrdatei nicht öffnen, läuft
/// `body` ohne Sperre (wie vorher), statt das Speichern scheitern zu lassen.
public enum MCPConfigLock {
    public static let fileName = ".mcp.json.lock"
    private static let log = Logger(subsystem: "dev.hauss.lotse", category: "mcp-lock")

    public static func withLock<T, E: Error>(_ mcpFile: URL, _ body: () throws(E) -> T) throws(E) -> T {
        let path = mcpFile.deletingLastPathComponent().appendingPathComponent(fileName).path
        let fd = open(path, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else {
            log.error("Sperre für mcp.json nicht geöffnet (errno \(errno, privacy: .public))")
            return try body()
        }
        defer { close(fd) } // gibt die Sperre frei
        while flock(fd, LOCK_EX) != 0 {
            guard errno == EINTR else {
                log.error("Sperre für mcp.json nicht gesetzt (errno \(errno, privacy: .public))")
                break
            }
        }
        return try body()
    }
}

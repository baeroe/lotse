import Foundation
import os

/// Prozesse über libproc und `sysctl`, ohne Shell und ohne `ps` (Design-Nachtrag Leitstelle): nur noch für einen bekannten
/// claude-Prozess (Eltern-Kette für den Sprung, Lebenszeichen). Kein regelmäßiger Lauf mehr über alle Prozesse.
public enum ProcessScan {
    /// Lebt der Prozess noch (auch eines anderen Nutzers: dann `EPERM`)?
    public static func isAlive(_ pid: Int32) -> Bool {
        guard pid > 0 else { return false }
        return kill(pid, 0) == 0 || errno == EPERM
    }

    /// Eltern-Kette ab `pid` (ohne `pid`, ohne launchd), höchstens 32 Stufen; für den Sprung zur Terminal-App.
    public static func ancestors(of pid: Int32) -> [Int32] {
        var out: [Int32] = []
        var cur = pid
        while out.count < 32, let info = bsdInfo(cur) {
            let parent = Int32(info.pbi_ppid)
            guard parent > 1, parent != cur else { break }
            out.append(parent)
            cur = parent
        }
        return out
    }

    /// Terminal des Prozesses (`/dev/ttys012`) oder nil (keins, Prozess weg).
    public static func tty(of pid: Int32) -> String? {
        guard pid > 0, let info = bsdInfo(pid) else { return nil }
        let dev = dev_t(bitPattern: info.e_tdev)
        guard dev != 0, dev != -1, let name = devname(dev, S_IFCHR) else { return nil }
        let tty = "/dev/" + String(cString: name)
        return SessionLocation.validTTY(tty) ? tty : nil
    }

    /// Umgebung eines eigenen Prozesses (`KERN_PROCARGS2`); nil, wenn sie sich nicht lesen lässt.
    public static func environment(of pid: Int32) -> [String: String]? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard pid > 0, sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0 else { return nil }
        return parseProcArgs(Array(buffer.prefix(size)))?.environment
    }

    // MARK: libproc

    static func bsdInfo(_ pid: Int32) -> proc_bsdinfo? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        return proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size ? info : nil
    }

    /// `KERN_PROCARGS2`: argc, Pfad der Datei, Füllnullen, dann die Argumente.
    static func arguments(_ pid: Int32) -> (executable: String, argv: [String])? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0 else { return nil }
        return parseProcArgs(Array(buffer.prefix(size))).map { ($0.executable, $0.argv) }
    }

    /// argc, Pfad, Füllnullen, argv, dann die Umgebung (`NAME=wert`, bis zu einem leeren Eintrag).
    static func parseProcArgs(_ bytes: [UInt8]) -> (executable: String, argv: [String], environment: [String: String])? {
        guard bytes.count > 4 else { return nil }
        let argc = Int(bytes[0]) | Int(bytes[1]) << 8 | Int(bytes[2]) << 16 | Int(bytes[3]) << 24
        guard argc > 0, argc < 4096 else { return nil }
        var i = 4
        let exeEnd = bytes[i...].firstIndex(of: 0) ?? bytes.count
        let exe = String(decoding: bytes[i..<exeEnd], as: UTF8.self)
        i = exeEnd
        while i < bytes.count, bytes[i] == 0 { i += 1 }
        var argv: [String] = []
        while argv.count < argc, i < bytes.count {
            let end = bytes[i...].firstIndex(of: 0) ?? bytes.count
            argv.append(String(decoding: bytes[i..<end], as: UTF8.self))
            i = end + 1
        }
        var environment: [String: String] = [:]
        while i < bytes.count, environment.count < 4096 {
            let end = bytes[i...].firstIndex(of: 0) ?? bytes.count
            guard end > i else { break }
            let entry = String(decoding: bytes[i..<end], as: UTF8.self)
            if let eq = entry.firstIndex(of: "="), eq != entry.startIndex, environment[String(entry[..<eq])] == nil {
                environment[String(entry[..<eq])] = String(entry[entry.index(after: eq)...])
            }
            i = end + 1
        }
        return argv.isEmpty ? nil : (exe, argv, environment)
    }
}

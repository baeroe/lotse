import Foundation

/// Diff zweier Stände für das Bestätigungsfenster: je Datei ein Kopf, dann alle wegfallenden („− “) und neuen („+ “) Zeilen,
/// vollständig und mit sichtbar gemachten unsichtbaren Zeichen (`ChangeText`). Binärdateien nur mit Größe.
public enum ChangeDiff {
    /// Über diese Zeilenzahl (Produkt beider Seiten) kein LCS mehr: alles Alte raus, alles Neue rein.
    static let maxCells = 4_000_000

    public static func text(old: Snapshot?, new: Snapshot) -> String {
        let before = Dictionary((old?.files ?? []).map { ($0.path, $0) }, uniquingKeysWith: { $1 })
        let after = Dictionary(new.files.map { ($0.path, $0) }, uniquingKeysWith: { $1 })
        var blocks: [String] = []
        for path in Set(before.keys).union(after.keys).sorted() {
            let shown = ChangeText.visible(path)
            switch (before[path], after[path]) {
            case (nil, let n?):
                blocks.append(([ApprovalTexts.diffNewFile(shown, executable: n.executable)] + lines(n.data, mark: "+ ")).joined(separator: "\n"))
            case (_?, nil):
                blocks.append(ApprovalTexts.diffRemovedFile(shown))
            case (let o?, let n?) where o != n:
                var out = [ApprovalTexts.diffChangedFile(shown)]
                if o.executable != n.executable { out.append(ApprovalTexts.diffExecutable(n.executable)) }
                if o.data != n.data { out.append(diff(o.data, n.data)) }
                blocks.append(out.joined(separator: "\n"))
            default: break
            }
        }
        return blocks.joined(separator: "\n\n")
    }

    static func text(_ data: Data) -> String? {
        guard !data.contains(0) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func lines(_ data: Data, mark: String) -> [String] {
        guard let t = text(data) else { return [ApprovalTexts.diffBinary(data.count)] }
        if t.isEmpty { return [ApprovalTexts.diffEmpty] }
        var all = ChangeText.normalizedLines(t)
        if all.count > 1, all.last == "" { all.removeLast() } // Zeilenumbruch am Dateiende ist keine eigene Zeile
        return all.map { mark + ChangeText.visible($0) }
    }

    static func diff(_ old: Data, _ new: Data) -> String {
        guard let a = text(old), let b = text(new) else { return ApprovalTexts.diffBinaryChanged(old.count, new.count) }
        let la = ChangeText.normalizedLines(a).count, lb = ChangeText.normalizedLines(b).count
        if la * lb > maxCells { return (lines(old, mark: "− ") + lines(new, mark: "+ ")).joined(separator: "\n") }
        if a.isEmpty { return lines(new, mark: "+ ").joined(separator: "\n") }
        let d = ChangeText.diff(old: a, new: b)
        return d.isEmpty ? ApprovalTexts.diffInvisibleOnly : d
    }
}

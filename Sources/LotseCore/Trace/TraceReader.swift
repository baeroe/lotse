import Foundation
import os

public struct TraceTool: Equatable, Sendable {
    public var name: String
    public var arguments: JSONValue
    public var ok: Bool
    public var ms: Int
    public var result: String
    public var images: Int

    public init(name: String, arguments: JSONValue, ok: Bool, ms: Int, result: String, images: Int = 0) {
        self.name = name; self.arguments = arguments; self.ok = ok; self.ms = ms; self.result = result; self.images = images
    }
}

public struct TraceApproval: Equatable, Sendable {
    public var summary: String
    public var asked: Bool
    public var reason: String?
    public var answer: String
    public var said: String?
    public var level: String

    public init(summary: String, asked: Bool, reason: String?, answer: String, said: String?, level: String) {
        self.summary = summary; self.asked = asked; self.reason = reason; self.answer = answer; self.said = said; self.level = level
    }
}

/// Prüfer in „Auto“ (Zeile `judge`, Freiheit-Design A3).
public struct TraceJudge: Equatable, Sendable {
    public var tool: String
    public var decision: String
    public var reason: String
    public var ms: Int
    public var failure: String?

    public init(tool: String, decision: String, reason: String, ms: Int, failure: String? = nil) {
        self.tool = tool; self.decision = decision; self.reason = reason; self.ms = ms; self.failure = failure
    }
}

/// Beleg eines Laufs (Zeile `receipt`, `RunReceipt`).
public struct TraceReceipt: Equatable, Sendable {
    public struct Write: Equatable, Sendable, Decodable {
        public var tool: String
        public var auth: String
        public var ok: Bool
        public var evidence: String?
        /// Entscheidung des Prüfers, wenn er gefragt wurde.
        public var judge: String?

        public init(tool: String, auth: String, ok: Bool, evidence: String? = nil, judge: String? = nil) {
            self.tool = tool; self.auth = auth; self.ok = ok; self.evidence = evidence; self.judge = judge
        }
    }

    /// talk, watch oder etwas anderes (z. B. bench).
    public var trigger: String
    public var key: String?
    public var watchID: String?
    public var title: String?
    public var provider: String
    public var model: String
    public var think: String
    public var level: String
    public var writes: [Write]
    public var end: String

    public init(trigger: String, key: String? = nil, watchID: String? = nil, title: String? = nil, provider: String, model: String,
                think: String, level: String, writes: [Write], end: String) {
        self.trigger = trigger; self.key = key; self.watchID = watchID; self.title = title; self.provider = provider
        self.model = model; self.think = think; self.level = level; self.writes = writes; self.end = end
    }
}

public struct TraceEntry: Equatable, Sendable {
    public enum Event: Equatable, Sendable {
        case turnStart
        case turnEnd(reason: String, steps: Int)
        case user(text: String, context: String?, via: String?)
        case assistant(text: String)
        case tool(TraceTool)
        case approval(TraceApproval)
        case receipt(TraceReceipt)
        case judge(TraceJudge)
    }

    public var seq: Int
    public var time: Date?
    public var event: Event

    public init(seq: Int, time: Date?, event: Event) { self.seq = seq; self.time = time; self.event = event }
}

/// Liest eine Trace-Datei (nur lesen) und läuft ihr nach: `refresh()` liest nur, was seit dem letzten Mal angehängt wurde.
/// Nur gewöhnliche Dateien (ein Symlink an der Stelle wird nie verfolgt). Große Dateien: nur die letzten `maxBytes`, höchstens
/// `maxEntries` Einträge, `truncated` sagt dann, dass Älteres fehlt. Kaputte und unbekannte Zeilen fallen weg; sortiert nach `seq`
/// (Freigaben holen ihre Nummer beim Fragen, stehen in der Datei aber nach der Antwort darauf).
public struct TraceFeed: Sendable {
    public enum State: Equatable, Sendable { case missing, ok, unreadable }

    public let url: URL
    public let maxBytes: Int
    public let maxEntries: Int
    public private(set) var entries: [TraceEntry] = []
    public private(set) var state = State.missing
    /// Ältere Zeilen der Datei sind nicht dabei (zu groß oder zu viele).
    public private(set) var truncated = false

    private struct Identity: Equatable, Sendable { var device: Int32; var inode: UInt64 }
    private var identity: Identity?
    /// Bis hierhin gelesen.
    private var offset = 0
    /// Angefangene letzte Zeile, kommt mit dem nächsten Lesen zusammen.
    private var partial = Data()
    /// Das Lesen beginnt mitten in einer Zeile: bis zum nächsten Zeilenende verwerfen.
    private var skipToNewline = false

    private static let logger = Logger(subsystem: "dev.hauss.lotse", category: "trace")

    public init(url: URL, maxBytes: Int = 2 << 20, maxEntries: Int = 2000) {
        self.url = url
        self.maxBytes = max(1, maxBytes)
        self.maxEntries = max(1, maxEntries)
    }

    /// Liest Neues; true, wenn sich `entries`, `state` oder `truncated` geändert haben.
    @discardableResult public mutating func refresh() -> Bool {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return reset(to: errno == ENOENT ? .missing : .unreadable) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG else { return reset(to: .unreadable) }
        let size = Int(st.st_size)
        let id = Identity(device: st.st_dev, inode: st.st_ino)
        var changed = false
        // Andere Datei an der Stelle oder kürzer geworden: von vorn.
        if id != identity || size < offset {
            changed = reset(to: .ok)
            identity = id
        }
        if state != .ok { state = .ok; changed = true }
        guard size > offset else { return changed }

        var start = offset
        if size - offset > maxBytes {
            // Mehr Neues als erlaubt: nur das Ende; was davor stand, passt nicht mehr dazu (Lücke).
            start = size - maxBytes - 1  // ein Byte davor: ist es ein Zeilenende, ist die erste Zeile ganz
            if start > 0 {  // sonst (offset 0, ein Byte über der Grenze) einfach alles lesen
                entries.removeAll()
                partial.removeAll()
                skipToNewline = true
                truncated = true
                changed = true
            }
        }
        let data: Data
        do {
            try handle.seek(toOffset: UInt64(start))
            data = try handle.read(upToCount: size - start) ?? Data()
        } catch {
            Self.logger.error("Protokoll nicht lesbar: \(error.localizedDescription, privacy: .public)")
            return reset(to: .unreadable) || changed
        }
        offset = start + data.count
        return append(data) || changed
    }

    private mutating func append(_ data: Data) -> Bool {
        var chunk = partial + data
        if skipToNewline {
            guard let end = chunk.firstIndex(of: 0x0A) else { partial = Data(); return false }
            chunk = chunk[chunk.index(after: end)...]
            skipToNewline = false
        }
        var lines = chunk.split(separator: 0x0A, omittingEmptySubsequences: false)
        partial = Data(lines.removeLast())
        var dropped = false
        if partial.count > maxBytes {  // eine Zeile ohne Ende, größer als alles Erlaubte: fällt weg, mit Hinweis
            partial = Data()
            skipToNewline = true
            dropped = !truncated
            truncated = true
        }
        let decoder = JSONDecoder()
        let new = lines.compactMap { TraceReader.entry(from: Data($0), decoder: decoder) }
        guard !new.isEmpty else { return dropped }
        let inOrder = zip(new, new.dropFirst()).allSatisfy { $0.seq <= $1.seq } && (entries.last?.seq ?? .min) <= new[0].seq
        entries += new
        if !inOrder {
            // Stabil: gleiche Nummern (alte Zeilen ohne seq) bleiben in Dateireihenfolge.
            entries = entries.enumerated().sorted { ($0.element.seq, $0.offset) < ($1.element.seq, $1.offset) }.map(\.element)
        }
        if entries.count > maxEntries {
            entries.removeFirst(entries.count - maxEntries)
            truncated = true
        }
        return true
    }

    private mutating func reset(to newState: State) -> Bool {
        let changed = !entries.isEmpty || truncated || state != newState
        entries = []
        truncated = false
        state = newState
        identity = nil
        offset = 0
        partial = Data()
        skipToNewline = false
        return changed
    }
}

public enum TraceReader {
    /// Tage („2026-12-16“) mit einer Trace-Datei im Ordner, neueste zuerst; nur gewöhnliche Dateien, keine Symlinks.
    public static func days(in directory: URL) -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.compactMap { name -> String? in
            guard name.range(of: #"^trace-\d{4}-\d\d-\d\d\.jsonl$"#, options: .regularExpression) != nil else { return nil }
            var st = stat()
            guard lstat(directory.appendingPathComponent(name).path, &st) == 0, st.st_mode & S_IFMT == S_IFREG else { return nil }
            return String(name.dropFirst(6).dropLast(6))
        }.sorted(by: >)
    }

    public static func file(for day: String, in directory: URL) -> URL {
        directory.appendingPathComponent("trace-\(day).jsonl")
    }

    /// Felder, wie `TraceLog` sie schreibt; ein falscher Typ macht die Zeile unbrauchbar.
    private struct Raw: Decodable {
        var kind: String
        var seq: Int?
        var t: String?
        var event, reason, text, context, via, name, result, summary, answer, said, level, tool, decision, failure: String?
        var trigger, key, watchId, title, provider, model, think, end: String?
        var writes: [TraceReceipt.Write]?
        var steps, ms, images: Int?
        var ok, asked: Bool?
        var arguments: JSONValue?
    }

    static func entry(from line: Data, decoder: JSONDecoder) -> TraceEntry? {
        guard let raw = try? decoder.decode(Raw.self, from: line) else { return nil }
        let event: TraceEntry.Event
        switch raw.kind {
        case "turn":
            switch raw.event {
            case "start": event = .turnStart
            case "end": event = .turnEnd(reason: raw.reason ?? "", steps: raw.steps ?? 0)
            default: return nil
            }
        case "user":
            guard let text = raw.text else { return nil }
            event = .user(text: text, context: raw.context, via: raw.via)
        case "assistant":
            event = .assistant(text: raw.text ?? "")
        case "tool":
            guard let name = raw.name else { return nil }
            event = .tool(TraceTool(name: name, arguments: raw.arguments ?? .object([:]), ok: raw.ok ?? true, ms: raw.ms ?? 0,
                                    result: raw.result ?? "", images: raw.images ?? 0))
        case "approval":
            guard let summary = raw.summary else { return nil }
            event = .approval(TraceApproval(summary: summary, asked: raw.asked ?? (raw.reason != nil), reason: raw.reason,
                                            answer: raw.answer ?? "", said: raw.said, level: raw.level ?? ApprovalLevel.auto.rawValue))
        case "receipt":
            guard let trigger = raw.trigger else { return nil }
            event = .receipt(TraceReceipt(trigger: trigger, key: raw.key, watchID: raw.watchId, title: raw.title,
                                          provider: raw.provider ?? "", model: raw.model ?? "", think: raw.think ?? "",
                                          level: raw.level ?? ApprovalLevel.auto.rawValue, writes: raw.writes ?? [], end: raw.end ?? ""))
        case "judge":
            guard let tool = raw.tool, let decision = raw.decision else { return nil }
            event = .judge(TraceJudge(tool: tool, decision: decision, reason: raw.reason ?? "", ms: raw.ms ?? 0, failure: raw.failure))
        default:
            return nil  // llm, firstWord und Unbekanntes gehören nicht ins Gespräch
        }
        return TraceEntry(seq: raw.seq ?? 0, time: raw.t.flatMap(time), event: event)
    }

    private static func time(_ text: String) -> Date? {
        (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(text)) ?? (try? Date.ISO8601FormatStyle().parse(text))
    }
}

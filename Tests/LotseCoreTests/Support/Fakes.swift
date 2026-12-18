import CoreGraphics
import Foundation
@testable import LotseCore

/// Gemeinsames Aufrufprotokoll, damit die Reihenfolge über mehrere Fakes prüfbar ist.
final class CallLog: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String] = []
    var entries: [String] { lock.withLock { items } }
    func add(_ s: String) { lock.withLock { items.append(s) } }
}

final class FakeProvider: ToolProvider, @unchecked Sendable {
    let toolSpecs: [ToolSpec]
    let log: CallLog
    var action: @Sendable (ToolCall) -> ActionDescription
    var result: @Sendable (ToolCall) -> ToolResult
    private let lock = NSLock()
    private var _runs: [ToolCall] = []
    var runs: [ToolCall] { lock.withLock { _runs } }
    var onRun: @Sendable () async -> Void = {}

    init(
        names: [String], readOnly: Set<String> = [], log: CallLog = CallLog(),
        action: @escaping @Sendable (ToolCall) -> ActionDescription = { _ in ActionDescription(kind: .look, summary: "x") },
        result: @escaping @Sendable (ToolCall) -> ToolResult = { _ in .ok("ok") }
    ) {
        toolSpecs = names.map { ToolSpec(name: $0, description: "d:\($0)", parameters: .object([:]), readOnly: readOnly.contains($0)) }
        self.log = log
        self.action = action
        self.result = result
    }

    func specs() async -> [ToolSpec] { toolSpecs }
    func describe(_ call: ToolCall) async -> ActionDescription { log.add("describe"); return action(call) }
    func run(_ call: ToolCall) async -> ToolResult {
        log.add("run")
        lock.withLock { _runs.append(call) }
        await onRun()
        return result(call)
    }
}

final class FakeAnnouncer: ActionAnnouncing, @unchecked Sendable {
    let log: CallLog
    var shouldThrow = false
    init(log: CallLog = CallLog()) { self.log = log }
    func announce(_ action: ActionDescription) async throws {
        log.add("announce")
        if shouldThrow { throw CancellationError() }
    }
}

final class FakeConfirmer: Confirming, @unchecked Sendable {
    let log: CallLog
    var answer: ConfirmationAnswer
    /// Läuft während der Rückfrage (z. B. um die Umgebung zu verändern).
    var onConfirm: @Sendable () -> Void = {}
    private let lock = NSLock()
    private var _asked: [(ActionDescription, String)] = []
    var asked: [(ActionDescription, String)] { lock.withLock { _asked } }
    init(answer: ConfirmationAnswer = .yes, log: CallLog = CallLog()) { self.answer = answer; self.log = log }
    func confirm(_ action: ActionDescription, reason: String) async -> ConfirmationAnswer {
        log.add("confirm")
        lock.withLock { _asked.append((action, reason)) }
        onConfirm()
        return answer
    }
}

/// Prüfer mit fester Entscheidung; merkt sich, was er sah.
final class FakeJudge: ActionJudging, @unchecked Sendable {
    let decision: JudgeVerdict.Decision
    let reason: String
    private let lock = NSLock()
    private var _seen: [JudgeRequest] = []
    var seen: [JudgeRequest] { lock.withLock { _seen } }
    init(_ decision: JudgeVerdict.Decision, reason: String = "passt") { self.decision = decision; self.reason = reason }
    func judge(_ request: JudgeRequest) async -> JudgeVerdict {
        lock.withLock { _seen.append(request) }
        return JudgeVerdict(decision: decision, reason: reason, ms: 5, model: "fake")
    }
}

final class FakeLLM: LLMClient, @unchecked Sendable {
    enum Reply { case chunks([ChatChunk]), fail(any Error) }

    private let lock = NSLock()
    private var replies: [Reply]
    private var _requests: [ChatRequest] = []
    /// Läuft vor dem Chunk mit diesem Index (je Antwort); zum Warten oder Blockieren.
    var beforeChunk: @Sendable (Int) async -> Void = { _ in }
    var requests: [ChatRequest] { lock.withLock { _requests } }

    /// Die letzte Antwort wiederholt sich, wenn die Liste aufgebraucht ist.
    init(_ replies: [Reply]) { self.replies = replies }

    func chat(_ request: ChatRequest) -> AsyncThrowingStream<ChatChunk, Error> {
        let reply: Reply = lock.withLock {
            _requests.append(request)
            return replies.count > 1 ? replies.removeFirst() : replies[0]
        }
        let hook = beforeChunk
        return AsyncThrowingStream { cont in
            let task = Task {
                switch reply {
                case .fail(let e): cont.finish(throwing: e)
                case .chunks(let chunks):
                    for (i, c) in chunks.enumerated() {
                        await hook(i)
                        if Task.isCancelled { break }
                        cont.yield(c)
                    }
                    cont.finish()
                }
            }
            cont.onTermination = { _ in task.cancel() }
        }
    }

    func listModels() async throws -> [String] { [] }
    func preload(model: String, keepAlive: String) async throws {}
}

final class FakeScreenReader: ScreenReading, @unchecked Sendable {
    private let lock = NSLock()
    var screenshotResult: Result<Screenshot, CapabilityError> = .success(Screenshot(jpeg: Data([1, 2, 3]), captureRect: CGRect(x: 0, y: 0, width: 100, height: 50)))
    var appScreenshotResult: Result<Screenshot, CapabilityError> = .failure(.appNotRunning("?"))
    var context = FrontContext(app: "A", window: "W")
    private var _calls: [String] = []
    /// Aufrufe („screenshot“, „screenshot Helium“).
    var calls: [String] { lock.withLock { _calls } }

    func screenshot() async throws -> Screenshot {
        lock.withLock { _calls.append("screenshot") }
        return try screenshotResult.get()
    }
    func screenshot(app: String) async throws -> Screenshot {
        lock.withLock { _calls.append("screenshot \(app)") }
        return try appScreenshotResult.get()
    }
    func frontContext() async -> FrontContext { context }
    /// Bildschirme (`displays()`); leer wie ein Leser ohne Liste.
    var displayList = DisplayList([])
    func displays() async -> DisplayList { displayList }
    func screenshot(display id: UInt32) async throws -> Screenshot {
        lock.withLock { _calls.append("screenshot display \(id)") }
        guard let d = displayList.displays.first(where: { $0.id == id }) else { throw CapabilityError.failed("gone") }
        return Screenshot(jpeg: Data([UInt8(id)]), captureRect: d.frame, preview: Data([UInt8(100 + id)]))
    }
}

final class FakeOpener: Opening, @unchecked Sendable {
    private let lock = NSLock()
    private var _calls: [String] = []
    var calls: [String] { lock.withLock { _calls } }
    /// Wird bei jedem Aufruf geworfen (nach dem Protokollieren).
    var error: (any Error)?
    private func rec(_ s: String) throws { lock.withLock { _calls.append(s) }; if let error { throw error } }
    /// Installierte Apps für `resolve`; nil: jeder Name gilt als vorhanden.
    var apps: [String]?
    func open(app: String) async throws { try rec("app \(app)") }
    func open(url: URL) async throws { try rec("url \(url.absoluteString)") }
    func resolve(app: String) async -> AppResolution {
        guard let apps else { return .found(app) }
        return AppNameMatch.resolve(app, among: apps.map { AppCandidate(name: $0) })
    }
}

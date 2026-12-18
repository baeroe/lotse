import Foundation
import LotseCore
@testable import LotseMCP

/// Hält Aufrufer an, bis `open()` kommt; so lassen sich überlappende `connect`/`callTool` nachstellen.
final class Gate: @unchecked Sendable {
    private let lock = NSLock()
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var isOpen = false
    var waiting: Int { lock.withLock { waiters.count } }

    func wait() async {
        await withCheckedContinuation { c in
            lock.lock()
            if isOpen { lock.unlock(); c.resume() } else { waiters.append(c); lock.unlock() }
        }
    }
    func open() {
        let w = lock.withLock { isOpen = true; defer { waiters = [] }; return waiters }
        w.forEach { $0.resume() }
    }
    func untilWaiting(_ n: Int) async {
        for _ in 0..<5000 where waiting < n { try? await Task.sleep(for: .milliseconds(1)) }
    }
}

/// Liefert nur beim ersten Aufruf `true`.
final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var used = false
    func take() -> Bool { lock.withLock { defer { used = true }; return !used } }
}

final class FakeSession: MCPSession, @unchecked Sendable {
    private let lock = NSLock()
    private var _closed = false
    private var _closeCount = 0
    private var _calls: [(String, JSONValue)] = []
    private var _result: ToolResult = .ok("ok")
    private var _callError: (any Error)?
    private var _listError: (any Error)?
    private var _callGate: Gate?
    private var _closeGate: Gate?
    let tools: [ToolSpec]
    init(tools: [ToolSpec]) { self.tools = tools }
    var result: ToolResult { get { lock.withLock { _result } } set { lock.withLock { _result = newValue } } }
    var callError: (any Error)? { get { lock.withLock { _callError } } set { lock.withLock { _callError = newValue } } }
    var listError: (any Error)? { get { lock.withLock { _listError } } set { lock.withLock { _listError = newValue } } }
    var callGate: Gate? { get { lock.withLock { _callGate } } set { lock.withLock { _callGate = newValue } } }
    var closeGate: Gate? { get { lock.withLock { _closeGate } } set { lock.withLock { _closeGate = newValue } } }
    var closeCount: Int { lock.withLock { _closeCount } }
    var closed: Bool { lock.withLock { _closed } }
    var calls: [(String, JSONValue)] { lock.withLock { _calls } }
    func listTools() async throws -> [ToolSpec] {
        if let e = listError { throw e }
        return tools
    }
    func callTool(name: String, arguments: JSONValue) async throws -> ToolResult {
        lock.withLock { _calls.append((name, arguments)) }
        if let g = callGate { await g.wait() }
        if let e = callError { throw e }
        return result
    }
    func close() async {
        lock.withLock { _closed = true; _closeCount += 1 }
        if let g = closeGate { await g.wait() }
    }
}

struct FakeFailure: Error, CustomStringConvertible { let description: String }

final class FakeConnector: MCPConnecting, @unchecked Sendable {
    private let lock = NSLock()
    private var _connected: [(MCPServerConfig, FakeSession)] = []
    private var _tools: [String: [ToolSpec]] = [:]
    private var _failing: [String: String] = [:]
    private var _customize: (@Sendable (FakeSession) -> Void)?
    private var _holds: [String: Gate] = [:]
    var toolsByServer: [String: [ToolSpec]] { get { lock.withLock { _tools } } set { lock.withLock { _tools = newValue } } }
    var failing: [String: String] { get { lock.withLock { _failing } } set { lock.withLock { _failing = newValue } } }
    var customize: (@Sendable (FakeSession) -> Void)? { get { lock.withLock { _customize } } set { lock.withLock { _customize = newValue } } }
    var connected: [(MCPServerConfig, FakeSession)] { lock.withLock { _connected } }
    func count(_ name: String) -> Int { connected.filter { $0.0.name == name }.count }
    func session(_ name: String) -> FakeSession? { connected.last { $0.0.name == name }?.1 }
    func sessions(_ name: String) -> [FakeSession] { connected.filter { $0.0.name == name }.map(\.1) }
    /// Das nächste `connect` für `name` wartet auf das Gate (danach wird `failing` geprüft).
    func hold(_ name: String, _ gate: Gate) { lock.withLock { _holds[name] = gate } }

    func connect(_ config: MCPServerConfig, environment: [String: String]) async throws -> any MCPSession {
        if let g = lock.withLock({ _holds.removeValue(forKey: config.name) }) { await g.wait() }
        if let m = failing[config.name] { throw FakeFailure(description: m) }
        let s = FakeSession(tools: toolsByServer[config.name] ?? [])
        customize?(s)
        lock.withLock { _connected.append((config, s)) }
        return s
    }
}

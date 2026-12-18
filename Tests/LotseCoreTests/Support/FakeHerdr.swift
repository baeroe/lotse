import Foundation
@testable import LotseCore

/// herdr im Kleinen: Unix-Socket in einem Temp-Ordner, je Verbindung eine Anfrage-Zeile; `reply` liefert die Antwortzeilen
/// (danach schließt die Verbindung; `<wait>` wartet 0,2 s, `<hold>` hält sie offen bis `release()`). Merkt sich die Anfragen.
/// Nie das echte herdr.
final class FakeHerdr: @unchecked Sendable {
    let path: URL
    private let fd: Int32
    private let lock = NSLock()
    private var _requests: [JSONValue] = []
    var requests: [JSONValue] { lock.withLock { _requests } }
    private let reply: @Sendable (JSONValue) -> [String]
    private let held = NSCondition()
    private var released = false

    init(reply: @escaping @Sendable (JSONValue) -> [String]) throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true).appendingPathComponent("hd-" + UUID().uuidString.prefix(8))
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        path = dir.appendingPathComponent("herdr.sock")
        self.reply = reply
        fd = socket(AF_UNIX, SOCK_STREAM, 0)
        var addr = NoticeSocketServer.address(path.path)!
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        let ok = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
        guard ok == 0, listen(fd, 8) == 0 else { throw POSIXError(.EADDRINUSE) }
        let server = fd
        Thread.detachNewThread { [weak self] in
            while true {
                let c = accept(server, nil, nil)
                guard c >= 0 else { return }
                guard let self else { close(c); return }
                Thread.detachNewThread { self.serve(c) }
            }
        }
    }

    private func serve(_ c: Int32) {
        defer { close(c) }
        var data = Data(), buf = [UInt8](repeating: 0, count: 4096)
        while !data.contains(10) {
            let n = read(c, &buf, buf.count)
            guard n > 0 else { return }
            data.append(contentsOf: buf[..<n])
        }
        guard let request = try? JSONValue.parse(Data(data.prefix { $0 != 10 })) else { return }
        lock.withLock { _requests.append(request) }
        for line in reply(request) {
            if line == "<wait>" { Thread.sleep(forTimeInterval: 0.2); continue }
            if line == "<hold>" {
                held.withLock { while !released { held.wait() } }
                continue
            }
            let d = Data((line + "\n").utf8)
            _ = d.withUnsafeBytes { write(c, $0.baseAddress, d.count) }
        }
    }

    /// Lässt alle `<hold>` weiterlaufen (danach schließen ihre Verbindungen).
    func release() {
        held.withLock { released = true; held.broadcast() }
    }

    func stop() {
        release()
        shutdown(fd, SHUT_RDWR)
        close(fd)
        try? FileManager.default.removeItem(at: path.deletingLastPathComponent())
    }
}

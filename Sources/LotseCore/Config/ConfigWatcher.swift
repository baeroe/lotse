import Foundation
import os

/// Watches a directory tree (create/rename/delete in every watched directory, so replaced files are noticed) plus every
/// regular file in it (in-place writes) and calls `onChange` once per burst of events. `depth` counts the levels of
/// subdirectories that are watched: 0 only the directory and its files; 2 also `skills/` and `skills/<name>/` with their files,
/// but not `skills/<name>/references/`; nil every level (Lotse: a skill or tool is hashed at any depth, so a new file anywhere
/// in it must be noticed). Symlinked subdirectories are followed, each directory only once (no loops); everything is bounded
/// by `maxSources`. Top-level names in `excluding` are skipped (Lotse's own `state/`).
public final class ConfigWatcher: @unchecked Sendable {
    /// Upper bound for open descriptors (directories plus files).
    public static let maxSources = 1000

    private let directory: URL
    private let depth: Int?
    private let excluding: Set<String>
    private let debounce: Duration
    private let onChange: @Sendable () -> Void
    private let queue = DispatchQueue(label: "lotse.configwatcher")
    // Only touched on `queue`.
    private var dirSource: DispatchSourceFileSystemObject?
    private var sources: [DispatchSourceFileSystemObject] = []
    private var pending: DispatchWorkItem?
    private static let log = Logger(subsystem: "dev.hauss.lotse", category: "ConfigWatcher")

    public init(directory: URL, depth: Int? = 0, excluding: Set<String> = [], debounce: Duration = .milliseconds(300),
                onChange: @escaping @Sendable () -> Void) {
        self.directory = directory
        self.depth = depth
        self.excluding = excluding
        self.debounce = debounce
        self.onChange = onChange
    }

    public func start() {
        queue.sync {
            guard dirSource == nil else { return }
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            guard let s = makeSource(directory, mask: .all, handler: { [weak self] in self?.resync(); self?.fire() }) else {
                Self.log.error("cannot watch \(self.directory.path, privacy: .public)")
                return
            }
            dirSource = s
            resync()
        }
    }

    public func stop() {
        queue.sync {
            pending?.cancel(); pending = nil
            dirSource?.cancel(); dirSource = nil
            sources.forEach { $0.cancel() }; sources = []
        }
    }

    private func makeSource(_ url: URL, mask: DispatchSource.FileSystemEvent, handler: @escaping () -> Void) -> DispatchSourceFileSystemObject? {
        let fd = open(url.path, O_EVTONLY)
        guard fd >= 0 else { return nil }
        let s = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: mask, queue: queue)
        s.setEventHandler(handler: handler)
        s.setCancelHandler { close(fd) }
        s.resume()
        return s
    }

    /// Re-opens all sources below the root: a replaced file is a new inode the old descriptor no longer sees, and new
    /// subdirectories need their own source.
    private func resync() {
        sources.forEach { $0.cancel() }
        sources = []
        var budget = Self.maxSources
        var visited: Set<[UInt64]> = []
        var st = stat()
        if stat(directory.path, &st) == 0 { visited.insert([UInt64(st.st_dev), st.st_ino]) }
        walk(directory, level: 0, budget: &budget, visited: &visited)
        if budget <= 0 { Self.log.error("watching only the first \(Self.maxSources) entries below \(self.directory.path, privacy: .public)") }
    }

    private func walk(_ dir: URL, level: Int, budget: inout Int, visited: inout Set<[UInt64]>) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        for name in names.sorted() where budget > 0 {
            if level == 0, excluding.contains(name) { continue }
            let url = dir.appendingPathComponent(name)
            var st = stat()
            guard stat(url.path, &st) == 0 else { continue } // follows links; dangling ones are skipped
            switch st.st_mode & S_IFMT {
            case S_IFREG:
                if let s = makeSource(url, mask: [.write, .extend, .delete, .rename], handler: { [weak self] in self?.fire() }) {
                    sources.append(s); budget -= 1
                }
            case S_IFDIR where depth.map { level < $0 } ?? true:
                guard visited.insert([UInt64(st.st_dev), st.st_ino]).inserted else { continue } // link back up: skip
                if let s = makeSource(url, mask: [.write, .delete, .rename, .link], handler: { [weak self] in self?.resync(); self?.fire() }) {
                    sources.append(s); budget -= 1
                }
                walk(url, level: level + 1, budget: &budget, visited: &visited)
            default: break
            }
        }
    }

    private func fire() {
        pending?.cancel()
        let item = DispatchWorkItem { [onChange] in onChange() }
        pending = item
        let c = debounce.components
        queue.asyncAfter(deadline: .now() + .seconds(Int(c.seconds)) + .nanoseconds(Int(c.attoseconds / 1_000_000_000)), execute: item)
    }

    deinit { dirSource?.cancel(); sources.forEach { $0.cancel() } }
}

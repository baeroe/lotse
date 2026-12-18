import AppKit
import ApplicationServices
import LotseCore

/// Merkt die zuletzt aktive andere App (ist Lotse selbst vorn, gilt diese).
private nonisolated final class FrontTracker: @unchecked Sendable {
    private let lock = NSLock()
    private var other: pid_t?
    private let ownPID: pid_t

    init(ownPID: pid_t) {
        self.ownPID = ownPID
        other = NSWorkspace.shared.frontmostApplication.map(\.processIdentifier).flatMap { $0 == ownPID ? nil : $0 }
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: nil
        ) { [weak self] note in
            guard let self, let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app.processIdentifier != self.ownPID else { return }
            self.lock.withLock { self.other = app.processIdentifier }
        }
    }

    var pid: pid_t? {
        if let front = NSWorkspace.shared.frontmostApplication?.processIdentifier, front != ownPID { return front }
        return lock.withLock { other }
    }
}

/// Liest andere Apps über die Bedienungshilfen: Fenster (Titel, Rahmen) und Kontext der vorderen App, nie den ganzen Baum.
/// Ein Actor, nicht MainActor: die Aufrufe blockieren, wenn die andere App hängt.
public actor AXReader {
    private let ownPID: pid_t
    private let front: FrontTracker
    private var prepared: Set<pid_t> = []

    private static let contextLimit = Duration.milliseconds(300)
    private static let messagingTimeout: Float = 0.5
    private static let identity: [String] = [kAXRoleAttribute, kAXSubroleAttribute]
    private static let windowAttributes: [String] = [kAXTitleAttribute, kAXPositionAttribute, kAXSizeAttribute]

    static func isSecure(role: String, subrole: String?) -> Bool { role == "AXSecureTextField" || subrole == "AXSecureTextField" }

    /// Markierter Text wird nur gelesen, wenn die Rolle bekannt ist und kein Passwortfeld (fail closed).
    static func mayReadSelection(role: String, subrole: String?) -> Bool { !role.isEmpty && !isSecure(role: role, subrole: subrole) }

    public init(ownPID: pid_t) {
        self.ownPID = ownPID
        front = FrontTracker(ownPID: ownPID)
    }

    // MARK: Öffentlich

    /// Vorderstes Fenster der App `name` und ob sie im Hintergrund ist (für screenshot mit `app`).
    public func window(app name: String) throws -> (window: FrontWindow, background: Bool) {
        guard AXIsProcessTrusted() else { throw CapabilityError.permissionMissing("Accessibility") }
        let pid = try pid(named: name)
        let appName = NSRunningApplication(processIdentifier: pid)?.localizedName ?? name
        guard let el = windowElement(prepare(pid)), let info = windowInfo(el) else { throw CapabilityError.noWindow(app: appName) }
        return (FrontWindow(pid: pid, frame: info.frame, title: info.title.isEmpty ? appName : info.title, app: appName), pid != front.pid)
    }

    /// Laufende normale App mit diesem Namen (ohne Lotse), Groß-/Kleinschreibung egal.
    private func pid(named name: String) throws -> pid_t {
        let apps = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.processIdentifier != ownPID && !$0.isTerminated }
            .map { (pid: $0.processIdentifier, name: $0.localizedName ?? "") }
        guard let pid = Self.match(name, in: apps) else { throw CapabilityError.appNotRunning(name) }
        return pid
    }

    static func match(_ name: String, in apps: [(pid: Int32, name: String)]) -> Int32? {
        guard !name.isEmpty else { return nil }
        return apps.first { $0.name.compare(name, options: .caseInsensitive) == .orderedSame }?.pid
    }

    public func frontContext() -> FrontContext {
        guard let pid = front.pid, let app = NSRunningApplication(processIdentifier: pid) else { return FrontContext(app: "", window: "") }
        let name = app.localizedName ?? ""
        guard AXIsProcessTrusted() else { return FrontContext(app: name, window: "") }
        // Läuft vor jedem Agent-Zug: eigene kurze Grenze, bei Zeitüberschreitung kommt zurück, was schon da ist.
        let appEl = prepare(pid)
        AXUIElementSetMessagingTimeout(appEl, 0.15)
        defer { AXUIElementSetMessagingTimeout(appEl, Self.messagingTimeout) }
        let limit = ContinuousClock.now + Self.contextLimit
        var ctx = FrontContext(app: name, window: "")
        guard let window = windowElement(appEl) else { return ctx }
        // Titel und Dokument in einem Aufruf; AXDocument ist bei Safari die Adresse der Seite, bei Programmen eine Datei.
        let w = multiple(window, [kAXTitleAttribute, kAXDocumentAttribute])
        ctx.window = (w?[0] as? String) ?? ""
        let document = w?[1] as? String
        let focused = ContinuousClock.now < limit ? element(copy(appEl, kAXFocusedUIElementAttribute)) : nil
        if let el = focused, ContinuousClock.now < limit {
            let id = fetchIdentity(el)
            if ContinuousClock.now < limit, Self.mayReadSelection(role: id.role, subrole: id.subrole) {
                ctx.selectedText = copy(el, kAXSelectedTextAttribute) as? String
            }
        }
        ctx.url = Self.pageURL(
            document: document, focused: focused,
            text: { el, attribute in
                switch self.copy(el, attribute) {
                case let s as String: s
                case let u as URL: u.absoluteString
                default: nil
                }
            },
            parent: { self.element(self.copy($0, kAXParentAttribute)) },
            inTime: { ContinuousClock.now < limit })
        return ctx
    }

    /// Höchstens so viele Schritte vom Fokus nach oben zur Webseite (`AXWebArea`); der Baum wird nie abgelaufen.
    static let maxParentSteps = 40

    /// Adresse der Seite im Browser, nur http/https: das Dokument des Fensters (Safari), sonst `AXURL` der äußersten
    /// `AXWebArea` über dem Fokus (Chromium wie Helium und Chrome, Firefox; die innerste wäre bei einem iframe dessen
    /// Adresse). Läuft nur nach oben, höchstens `maxParentSteps` Schritte und nur, solange `inTime`.
    static func pageURL<Node>(
        document: String?, focused: Node?, text: (Node, String) -> String?, parent: (Node) -> Node?, inTime: () -> Bool
    ) -> String? {
        if let document, WebAddress.url(document) != nil { return document }
        var node = focused, found: String?, steps = 0
        while let n = node, steps < maxParentSteps, inTime() {
            let role = text(n, kAXRoleAttribute)
            // Zeit vor jedem weiteren Aufruf prüfen: jeder kann bis zum Messaging-Timeout dauern.
            if role == "AXWebArea", inTime(), let u = text(n, "AXURL"), WebAddress.url(u) != nil { found = u }
            if role == kAXWindowRole || role == kAXApplicationRole || !inTime() { break }
            node = parent(n)
            steps += 1
        }
        return found
    }

    public func activeWindowFrame() -> CGRect? { activeWindow()?.frame }

    public func activeWindow() -> FrontWindow? {
        guard AXIsProcessTrusted(), let pid = front.pid, let window = windowElement(prepare(pid)), let info = windowInfo(window) else { return nil }
        let app = NSRunningApplication(processIdentifier: pid)?.localizedName ?? ""
        return FrontWindow(pid: pid, frame: info.frame, title: info.title.isEmpty ? app : info.title, app: app)
    }

    // MARK: Lesen

    /// Pro App einmal: Bedienungshilfen von Electron/Chromium einschalten, Zeitgrenze je Nachricht.
    private func prepare(_ pid: pid_t) -> AXUIElement {
        let app = AXUIElementCreateApplication(pid)
        if prepared.insert(pid).inserted {
            AXUIElementSetMessagingTimeout(app, Self.messagingTimeout) // vor dem ersten Aufruf, sonst gilt die Standardzeit
            _ = AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        }
        return app
    }

    private func windowElement(_ app: AXUIElement) -> AXUIElement? {
        if let w = element(copy(app, kAXFocusedWindowAttribute)) { return w }
        return (copy(app, kAXWindowsAttribute) as? [AXUIElement])?.first
    }

    /// Titel und Rahmen (Bildschirmpunkte, Ursprung oben links) eines Fensters; nil ohne Rahmen.
    private func windowInfo(_ el: AXUIElement) -> (title: String, frame: CGRect)? {
        guard let v = multiple(el, Self.windowAttributes) else { return nil }
        var p = CGPoint.zero, sz = CGSize.zero
        guard CFGetTypeID(v[1]) == AXValueGetTypeID(), AXValueGetValue(unsafeDowncast(v[1], to: AXValue.self), .cgPoint, &p),
              CFGetTypeID(v[2]) == AXValueGetTypeID(), AXValueGetValue(unsafeDowncast(v[2], to: AXValue.self), .cgSize, &sz)
        else { return nil }
        return ((v[0] as? String) ?? "", CGRect(origin: p, size: sz))
    }

    private func copy(_ el: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var v: CFTypeRef?
        return AXUIElementCopyAttributeValue(el, attribute as CFString, &v) == .success ? v : nil
    }

    private func element(_ v: CFTypeRef?) -> AXUIElement? {
        guard let v, CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        return unsafeDowncast(v, to: AXUIElement.self)
    }

    private func fetchIdentity(_ el: AXUIElement) -> (role: String, subrole: String?) {
        let v = multiple(el, Self.identity)
        return (v?[0] as? String ?? "", v?[1] as? String)
    }

    /// Ein Aufruf; fehlende Attribute kommen als AXValue vom Typ `.axError` zurück.
    private func multiple(_ el: AXUIElement, _ names: [String]) -> [CFTypeRef]? {
        var out: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(el, names as CFArray, [], &out) == .success,
              let values = out as? [CFTypeRef], values.count == names.count else { return nil }
        return values
    }
}

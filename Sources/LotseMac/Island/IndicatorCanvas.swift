import LotseCore
import SwiftUI

/// Der Indikator der Insel (Insel-Entwurf `docs/design/island/indicators.js`, „Ringwelle mit Gesicht"): eine frei schwebende
/// Form aus Licht, ohne Fläche dahinter und ohne Linie darunter. Gezeichnet mit Pfaden und Verläufen in einem `Canvas`, kein Weichzeichner, kein Shader; additives
/// Licht (`.plusLighter`) wirkt nur innerhalb der Zeichnung. Über hellen Fenstern trägt ein weicher dunkler Grund das Licht.
enum IndicatorDrawing {
    /// Zeichenfläche (Punkte) und Abstand der Form von ihrem oberen Rand.
    static let canvas = CGSize(width: 260, height: 140)
    static let top: Double = 26

    struct Geometry {
        let cx, cy, R: Double
        /// Strichmaß: 1 bei 56 pt Durchmesser.
        var u: Double { R / 28 }
    }

    static func draw(_ c: inout GraphicsContext, center: CGPoint, radius R: Double, motion P: IndicatorMotion, level L: IndicatorLevel) {
        let G = Geometry(cx: center.x, cy: center.y, R: R)
        ringwelle(&c, G, P, L)
        face(&c, G, P, L)
        marks(&c, G, P)
    }

    // MARK: Farben

    static func color(_ rgb: [Double], _ alpha: Double) -> Color {
        Color(.sRGB, red: rgb[0] / 255, green: rgb[1] / 255, blue: rgb[2] / 255, opacity: min(1, max(0, alpha)))
    }

    static func mix(_ a: [Double], _ b: [Double], _ t: Double) -> [Double] { (0..<3).map { a[$0] + (b[$0] - a[$0]) * t } }

    private static let white: [Double] = [255, 255, 255]
    private static let deep: [Double] = [3, 16, 20]

    private static func circle(_ x: Double, _ y: Double, _ r: Double) -> Path {
        Path(ellipseIn: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r))
    }

    private static func radial(_ stops: [(Double, Color)], _ x: Double, _ y: Double, _ r0: Double, _ r1: Double) -> GraphicsContext.Shading {
        .radialGradient(Gradient(stops: stops.map { Gradient.Stop(color: $0.1, location: $0.0) }),
                        center: CGPoint(x: x, y: y), startRadius: r0, endRadius: r1)
    }

    // MARK: Grund

    /// Dunkler, weicher Grund: trägt das Licht über hellen Fenstern, über dunklen verschwindet er.
    private static func shade(_ c: inout GraphicsContext, _ G: Geometry, strength s: Double, reach: Double) {
        let r = G.R * reach
        c.fill(circle(G.cx, G.cy, r), with: radial([
            (0, color([6, 30, 42], s)), (0.72, color([5, 24, 34], s * 0.92)), (0.9, color([5, 24, 34], s * 0.4)), (1, color([5, 24, 34], 0)),
        ], G.cx, G.cy, 0, r))
    }

    /// Dunkler Grund und Ringschein der Ringwelle.
    private static func ringGround(_ c: inout GraphicsContext, _ G: Geometry, _ P: IndicatorMotion) {
        shade(&c, G, strength: 0.66, reach: 0.98)
        let reach = G.R * (1.3 + 0.2 * P.glow)
        let a = (0.22 + 0.3 * P.glow + 0.25 * P.values.blink * P.pulse) * P.dim
        c.fill(circle(G.cx, G.cy, reach), with: radial([
            (0, color(P.rgb[1], 0)), (0.48, color(P.rgb[1], a)), (1, color(P.rgb[2], 0)),
        ], G.cx, G.cy, G.R * 0.25, reach))
    }

    // MARK: Ringwelle

    /// Drei Ringe, verflochten wie ein Tau; die Stimme läuft von oben nach beiden Seiten um den Ring.
    static func ringwelle(_ c: inout GraphicsContext, _ G: Geometry, _ P: IndicatorMotion, _ L: IndicatorLevel) {
        ringGround(&c, G, P)
        let N = 72, broken = P.values.broken > 0.5, v = P.values
        let own = 1.1 * v.amp * (1 - 0.5 * v.gain)
        for i in 0..<(broken ? 1 : 3) {
            var path = Path()
            var pen = false
            for n in 0...N {
                let a = Double(min(n, N - n)) / Double(N / 2)  // 0 oben … 1 unten
                if broken, a > 0.78 { pen = false; continue }  // Fehler: der Ring ist unten offen
                let phi = Double(n) / Double(N) * 2 * .pi
                let d = Double(i)
                let r = G.R * (0.76 + 0.05 * v.gain * L.slow
                    + own * sin(3 * phi + (i == 1 ? -1 : 1) * P.phase * (0.8 + 0.25 * d) + d * 2.1)
                    + 0.2 * v.gain * L.at(Int((a * 20).rounded())) * sin((4 + d) * phi - P.phase * (1.3 + 0.3 * d) + d * 1.7))
                let p = CGPoint(x: G.cx + sin(phi) * r, y: G.cy - cos(phi) * r)
                if pen { path.addLine(to: p) } else { path.move(to: p) }
                pen = true
            }
            let tone = broken ? P.rgb[0] : P.rgb[2 - i]
            var under = c
            under.stroke(path, with: .color(color(deep, 0.3 * P.dim)), style: StrokeStyle(lineWidth: 3.6 * G.u, lineCap: .round, lineJoin: .round))
            var light = c
            light.blendMode = .plusLighter
            let alpha = broken ? 1 : [0.6, 0.8, 1][i] * P.dim
            let width = max(1, (broken ? 1.5 : [1.2, 1.3, 1.6][i]) * G.u)
            light.stroke(path, with: .color(color(mix(tone, white, 0.25 * Double(i)), alpha)),
                         style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
        }
        // Erkennen und Arbeiten: ein Licht läuft auf dem Ring um
        let ride = max(v.ping, v.scan)
        if ride > 0.02 {
            let phi = (v.ping >= v.scan ? P.pingPos : P.scanPos) * 2 * .pi
            let x = G.cx + sin(phi) * G.R * 0.76, y = G.cy - cos(phi) * G.R * 0.76
            var light = c
            light.blendMode = .plusLighter
            light.fill(circle(x, y, 7 * G.u), with: radial([
                (0, color([255, 252, 244], 0.9 * ride)), (0.35, color(P.rgb[0], 0.4 * ride)), (1, color(P.rgb[0], 0)),
            ], x, y, 0, 7 * G.u))
        }
    }

    // MARK: Gesicht

    /// Zwei Augen und ein Mund aus Licht; der Ausdruck mischt sich aus den geglätteten Anteilen der Haltungen, Übergänge kommen
    /// von selbst.
    static func face(_ c: inout GraphicsContext, _ G: Geometry, _ P: IndicatorMotion, _ L: IndicatorLevel) {
        let R = G.R
        let hear = P.weight(.listen), think = P.weight(.recognize) + P.weight(.work), ask = P.weight(.confirm)
        let worry = P.weight(.error), alert = P.weight(.watch), calm = P.weight(.rest)
        let drift = P.still ? 0.7 : sin(P.now * 0.8)  // Arbeiten: der Blick wandert langsam hin und her
        let lid = IndicatorMotion.lid(at: P.now, still: P.still)
        let voice = P.still ? 0 : L.fast

        let gx = R * (0.09 * P.weight(.work) * drift + 0.08 * P.weight(.recognize))  // nachdenken: zur Seite und nach oben
        let gy = R * (-0.05 * think + 0.03 * worry)
        let tall = (1 + 0.22 * hear + 0.14 * hear * voice + 0.4 * alert + 0.2 * alert * P.flash - 0.16 * worry) * lid
        let wide = 1 + 0.15 * alert
        let glowing = (0.6 + 0.4 * P.dim) * (1 - 0.15 * worry)
        let ink = mix([255, 252, 244], P.rgb[0], 0.15 + 0.3 * worry + 0.2 * ask)

        var f = c
        f.translateBy(x: G.cx, y: G.cy)
        f.rotate(by: .radians(0.14 * ask))  // Rückfrage: der Kopf legt sich schief
        f.blendMode = .plusLighter
        for side in [-1.0, 1.0] {
            let raised = side > 0 ? ask : 0  // … und ein Auge hebt sich
            let x = side * R * 0.25 + gx, y = -R * 0.1 + gy - R * 0.06 * raised
            let rx = R * 0.075 * wide, ry = max(0.6, R * 0.105 * tall * (1 + 0.18 * raised))
            f.fill(circle(x, y, R * 0.26), with: radial([
                (0, color(P.rgb[0], (0.34 + 0.2 * hear * voice) * glowing)), (1, color(P.rgb[0], 0)),
            ], x, y, 0, R * 0.26))
            f.fill(Path(ellipseIn: CGRect(x: x - rx, y: y - ry, width: 2 * rx, height: 2 * ry)), with: .color(color(ink, 0.96 * glowing)))
        }
        // Mund: ein kurzer Bogen (zufrieden nach oben, besorgt nach unten, nachdenklich gerade und zur Seite), bei der Rückfrage
        // ein kleines „o"
        let mx = gx * 0.5 + R * 0.035 * think, my = R * 0.25
        let half = R * (0.11 + 0.04 * calm + 0.03 * hear + 0.02 * hear * voice - 0.03 * think - 0.02 * worry)
        let bend = R * (0.075 * calm + 0.05 * hear - 0.065 * worry)
        let style = StrokeStyle(lineWidth: max(1.1, 1.5 * G.u), lineCap: .round)
        var mouth = Path()
        mouth.move(to: CGPoint(x: mx - half, y: my - bend * 0.5))
        mouth.addQuadCurve(to: CGPoint(x: mx + half, y: my - bend * 0.5), control: CGPoint(x: mx, y: my + bend))
        f.stroke(mouth, with: .color(color(ink, 0.92 * glowing * (1 - ask))), style: style)
        if ask > 0.02 {
            f.stroke(Path(ellipseIn: CGRect(x: mx - R * 0.05, y: my - R * 0.06, width: R * 0.1, height: R * 0.12)),
                     with: .color(color(ink, 0.92 * glowing * ask)), style: style)
        }
    }

    // MARK: Wache

    /// Zwei Bögen über der Form, beim Erscheinen blitzen sie zweimal.
    static func marks(_ c: inout GraphicsContext, _ G: Geometry, _ P: IndicatorMotion) {
        let mark = P.values.mark
        guard mark >= 0.02 else { return }
        for j in 0..<2 {
            let r = G.R + (4.5 + 4.5 * Double(j)) * G.u * (1 + 0.3 * P.flash)
            var arc = Path()
            arc.addArc(center: CGPoint(x: G.cx, y: G.cy), radius: r, startAngle: .radians(-.pi * 0.72), endAngle: .radians(-.pi * 0.28),
                       clockwise: false)
            c.stroke(arc, with: .color(color(deep, 0.26 * mark)), style: StrokeStyle(lineWidth: max(2, 2.8 * G.u), lineCap: .round))
            c.stroke(arc, with: .color(color(P.rgb[0], [0.85, 0.5][j] * mark * (0.7 + 0.3 * P.flash))),
                     style: StrokeStyle(lineWidth: max(1, 1.3 * G.u), lineCap: .round))
        }
    }
}

/// Pegel des Mikrofons außerhalb von SwiftUI: die App schreibt je Puffer, nur der Indikator liest ihn je Bild (kein neuer
/// Zustand, kein neues Textlayout).
public final class IslandLevel {
    public var rms: Float = 0
    public init() {}
}

/// Zustand über die Bilder hinweg; ändert sich nur beim Zeichnen und löst daher kein neues Zeichnen aus.
final class IndicatorBox {
    var motion = IndicatorMotion()
    var level = IndicatorLevel()
    var last: Double?

    func advance(to time: Double, pose: IndicatorPose, tone: IndicatorTone?, rms: Float, reduceMotion: Bool) {
        motion.set(pose, tone: tone, at: time)
        level.advance(to: time, rms: pose == .listen ? rms : 0)
        let dt = last.map { min(0.05, max(0, time - $0)) } ?? 0
        last = time
        motion.step(at: time, dt: dt, level: level, reduceMotion: reduceMotion)
    }
}

/// Fester Stand für Bilder und die Vorschau in den Einstellungen.
public struct IndicatorSnapshot {
    public var motion: IndicatorMotion
    public var level: IndicatorLevel

    public init(motion: IndicatorMotion, level: IndicatorLevel) {
        self.motion = motion
        self.level = level
    }
}

/// Der Indikator als Ansicht: 260 × 140 pt, die Form beginnt 26 pt unter dem oberen Rand. `radius` folgt der Feder der Insel
/// (`Animatable`, keine Skalierung eines fertigen Bilds). Bildrate nach Haltung (`IndicatorPose.framesPerSecond`); ruht die
/// Haltung, steht das Bild nach dem Einschwingen und wird nur zum Lidschlag kurz geweckt.
struct IndicatorView: View, Animatable {
    var radius: Double
    let pose: IndicatorPose
    let tone: IndicatorTone?
    let level: IslandLevel?
    var snapshot: IndicatorSnapshot?
    /// Zeichenfläche und Abstand der Form von ihrer Oberkante; kleiner nur für die Vorschau in den Einstellungen.
    var area = IndicatorDrawing.canvas
    var top = IndicatorDrawing.top

    var animatableData: Double {
        get { radius }
        set { radius = newValue }
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var box = IndicatorBox()
    @State private var awake = true

    var body: some View {
        Group {
            if let snapshot {
                canvas { snapshot }
            } else {
                TimelineView(.animation(minimumInterval: 1 / pose.framesPerSecond, paused: !awake)) { context in
                    canvas {
                        box.advance(to: context.date.timeIntervalSinceReferenceDate, pose: pose, tone: tone, rms: level?.rms ?? 0,
                                    reduceMotion: reduceMotion)
                        return IndicatorSnapshot(motion: box.motion, level: box.level)
                    }
                }
                .task(id: WakeKey(pose: pose, tone: tone, reduce: reduceMotion)) { await keepAwake() }
            }
        }
        .frame(width: area.width, height: area.height)
        .accessibilityHidden(true)
    }

    private func canvas(_ state: @escaping () -> IndicatorSnapshot) -> some View {
        let radius = radius, top = top
        return Canvas { c, size in
            let s = state()
            IndicatorDrawing.draw(&c, center: CGPoint(x: size.width / 2, y: top + radius), radius: radius,
                                  motion: s.motion, level: s.level)
        }
    }

    private struct WakeKey: Equatable {
        let pose: IndicatorPose
        let tone: IndicatorTone?
        let reduce: Bool
    }

    /// Bewegte Haltungen zeichnen durchgehend; ruhende nach einem Wechsel 1,5 s (Einschwingen, Blitz der Wache), danach nur im
    /// Lidschlag (ohne „Bewegung reduzieren").
    private func keepAwake() async {
        awake = true
        if pose.isMoving(reduceMotion: reduceMotion) { return }
        try? await Task.sleep(for: .seconds(1.5))
        awake = false
        guard !reduceMotion else { return }
        while !Task.isCancelled {
            let now = Date().timeIntervalSinceReferenceDate
            let next = (now / IndicatorMotion.blinkEvery).rounded(.down) * IndicatorMotion.blinkEvery + IndicatorMotion.blinkEvery
            try? await Task.sleep(for: .seconds(max(0, next - now - 0.02)))
            guard !Task.isCancelled else { return }
            awake = true
            try? await Task.sleep(for: .seconds(2 * IndicatorMotion.blinkLength + 0.1))
            awake = false
        }
    }
}

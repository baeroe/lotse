// Erzeugt das Testbild für den Modell-Prüfstand: eine erfundene Web-App (nur Demo-Daten) mit sichtbarem Fehler.
// Aufruf: swift scripts/make-bug-png.swift Tests/Eval/fixtures/bug.png
import AppKit

let output = CommandLine.arguments.dropFirst().first ?? "Tests/Eval/fixtures/bug.png"
let size = NSSize(width: 1280, height: 800)
guard let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height), bitsPerSample: 8, samplesPerPixel: 4,
    hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
else { fatalError("Kein Bild") }
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
NSGraphicsContext.current?.cgContext.translateBy(x: 0, y: size.height)
NSGraphicsContext.current?.cgContext.scaleBy(x: 1, y: -1)  // Ursprung oben links

func rgb(_ r: Int, _ g: Int, _ b: Int) -> NSColor {
    NSColor(srgbRed: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: 1)
}
func box(_ rect: NSRect, _ color: NSColor, radius: CGFloat = 0, stroke: NSColor? = nil) {
    let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
    color.setFill()
    path.fill()
    if let stroke { stroke.setStroke(); path.lineWidth = 1; path.stroke() }
}
func text(_ s: String, at p: NSPoint, size: CGFloat, color: NSColor = rgb(30, 34, 40), weight: NSFont.Weight = .regular,
          mono: Bool = false) {
    let font = mono ? NSFont.monospacedSystemFont(ofSize: size, weight: weight) : NSFont.systemFont(ofSize: size, weight: weight)
    NSAttributedString(string: s, attributes: [.font: font, .foregroundColor: color]).draw(at: p)
}
// Flipped-Kontext: Text muss in einem flipped Grafik-Kontext gezeichnet werden, sonst steht er kopf.
NSGraphicsContext.current = NSGraphicsContext(cgContext: NSGraphicsContext.current!.cgContext, flipped: true)

// Browserfenster
box(NSRect(x: 0, y: 0, width: 1280, height: 800), rgb(244, 245, 248))
box(NSRect(x: 0, y: 0, width: 1280, height: 52), rgb(226, 228, 233))
for (i, c) in [rgb(255, 95, 86), rgb(255, 189, 46), rgb(39, 201, 63)].enumerated() {
    box(NSRect(x: 18 + i * 22, y: 19, width: 13, height: 13), c, radius: 6.5)
}
box(NSRect(x: 340, y: 12, width: 600, height: 28), .white, radius: 8)
text("portal.example.test/anmelden", at: NSPoint(x: 360, y: 17), size: 14, color: rgb(90, 96, 105))

// Kopfzeile der App
box(NSRect(x: 0, y: 52, width: 1280, height: 64), rgb(36, 52, 92))
text("Kundenportal Demo", at: NSPoint(x: 32, y: 70), size: 22, color: .white, weight: .semibold)
text("Hilfe   ·   Kontakt", at: NSPoint(x: 1090, y: 76), size: 15, color: rgb(200, 210, 235))

// Fehlermeldung
box(NSRect(x: 240, y: 150, width: 800, height: 76), rgb(253, 236, 236), radius: 8, stroke: rgb(220, 60, 60))
text("Anmeldung fehlgeschlagen", at: NSPoint(x: 262, y: 160), size: 17, color: rgb(180, 30, 30), weight: .semibold)
text("TypeError: Cannot read properties of undefined (reading 'email')", at: NSPoint(x: 262, y: 190), size: 16,
     color: rgb(200, 30, 30), mono: true)

// Anmeldekarte; der Knopf ragt über den rechten Rand und wird abgeschnitten.
let card = NSRect(x: 390, y: 260, width: 500, height: 420)
box(card, .white, radius: 12, stroke: rgb(214, 218, 226))
text("Anmelden", at: NSPoint(x: 422, y: 286), size: 26, weight: .bold)
text("E-Mail", at: NSPoint(x: 422, y: 346), size: 15, color: rgb(80, 86, 96))
box(NSRect(x: 422, y: 370, width: 436, height: 44), rgb(250, 250, 252), radius: 6, stroke: rgb(200, 204, 212))
text("demo@example.test", at: NSPoint(x: 436, y: 382), size: 16, color: rgb(60, 64, 72))
text("Passwort", at: NSPoint(x: 422, y: 432), size: 15, color: rgb(80, 86, 96))
box(NSRect(x: 422, y: 456, width: 436, height: 44), rgb(250, 250, 252), radius: 6, stroke: rgb(200, 204, 212))
text("••••••••••", at: NSPoint(x: 436, y: 468), size: 16, color: rgb(60, 64, 72))
NSGraphicsContext.saveGraphicsState()
NSBezierPath(rect: NSRect(x: card.minX, y: card.minY, width: card.width - 1, height: card.height)).addClip()
box(NSRect(x: 720, y: 530, width: 300, height: 52), rgb(37, 99, 235), radius: 8)
text("Einloggen", at: NSPoint(x: 838, y: 544), size: 19, color: .white, weight: .semibold)
NSGraphicsContext.restoreGraphicsState()
text("Passwort vergessen?", at: NSPoint(x: 422, y: 618), size: 15, color: rgb(37, 99, 235))

NSGraphicsContext.restoreGraphicsState()
guard let png = rep.representation(using: .png, properties: [:]) else { fatalError("Kein PNG") }
try png.write(to: URL(fileURLWithPath: output))

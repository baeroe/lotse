import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import LotseMac

/// Reine Teile von Kontext und screenshot mit `app`; echte Fenster liest kein Test.
@Suite struct AXReaderTests {
    @Test func selectionIsNeverReadFromSecureFields() {
        #expect(!AXReader.mayReadSelection(role: "AXSecureTextField", subrole: nil))
        #expect(!AXReader.mayReadSelection(role: "AXTextField", subrole: "AXSecureTextField"))
        #expect(!AXReader.mayReadSelection(role: "", subrole: nil)) // Rolle unbekannt: fail closed
        #expect(AXReader.mayReadSelection(role: "AXTextArea", subrole: nil))
    }

    @Test func appNameMatchesCaseInsensitively() {
        let apps: [(pid: Int32, name: String)] = [(3, "Safari"), (9, "Helium"), (12, "Systemeinstellungen")]
        #expect(AXReader.match("helium", in: apps) == 9)
        #expect(AXReader.match("HELIUM", in: apps) == 9)
        #expect(AXReader.match("Chrome", in: apps) == nil)
        #expect(AXReader.match("", in: apps) == nil)
    }

    @Test func captureWindowMatchesTheAXFrame() {
        let ax = CGRect(x: -2000, y: 0, width: 800, height: 600)
        let frames = [CGRect(x: 0, y: 0, width: 800, height: 600), CGRect(x: -2001, y: 1, width: 800, height: 600), CGRect(x: -2000, y: 0, width: 300, height: 20)]
        #expect(ScreenCapturer.bestWindow(frames, matching: ax) == 1)
        #expect(ScreenCapturer.bestWindow([CGRect(x: 0, y: 0, width: 800, height: 600)], matching: ax) == nil)   // zu weit weg
        #expect(ScreenCapturer.bestWindow([], matching: ax) == nil)
    }

    /// Vorschau für die Insel: längste Kante höchstens `Screenshot.previewPixels`, Seitenverhältnis bleibt, nie größer als das Bild.
    @Test func previewIsSmallJPEG() throws {
        func image(_ w: Int, _ h: Int) throws -> CGImage {
            let ctx = try #require(CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            ctx.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.6, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            return try #require(ctx.makeImage())
        }
        func size(_ data: Data?) throws -> CGSize {
            let jpeg = try #require(data)
            let src = try #require(CGImageSourceCreateWithData(jpeg as CFData, nil))
            #expect(CGImageSourceGetType(src) as String? == "public.jpeg")
            let img = try #require(CGImageSourceCreateImageAtIndex(src, 0, nil))
            return CGSize(width: img.width, height: img.height)
        }
        #expect(try size(ScreenCapturer.preview(try image(1280, 800))) == CGSize(width: 400, height: 250))
        #expect(try size(ScreenCapturer.preview(try image(600, 1200))) == CGSize(width: 200, height: 400))
        #expect(try size(ScreenCapturer.preview(try image(300, 100))) == CGSize(width: 300, height: 100))
    }

    // MARK: Adresse der Seite (Attrappen statt AX-Elementen)

    /// Ein Element der Attrappe: Rolle, AXURL, Eltern (Index) und ob es gelesen wurde.
    private final class FakeTree {
        struct Node { var role: String; var url: String? = nil; var parent: Int? = nil }
        var nodes: [Node]
        var reads = 0
        init(_ nodes: [Node]) { self.nodes = nodes }
        func text(_ i: Int, _ attribute: String) -> String? {
            reads += 1
            switch attribute {
            case "AXRole": return nodes[i].role
            case "AXURL": return nodes[i].url
            default: return nil
            }
        }
        func parent(_ i: Int) -> Int? { nodes[i].parent }
        func url(document: String? = nil, focused: Int?, inTime: () -> Bool = { true }) -> String? {
            AXReader.pageURL(document: document, focused: focused, text: text, parent: parent, inTime: inTime)
        }
    }

    @Test func pageURLFromWindowDocument() {
        let tree = FakeTree([FakeTree.Node(role: "AXTextField")])
        #expect(tree.url(document: "https://apple.com/de/", focused: 0) == "https://apple.com/de/")
        #expect(tree.reads == 0)  // Dokument reicht, kein Weg nach oben
    }

    @Test func pageURLFromOutermostWebArea() {
        // Fenster ← Webseite (https://a.test) ← iframe (https://ads.test) ← Link mit eigener AXURL (Fokus)
        let tree = FakeTree([
            .init(role: "AXWindow"),
            .init(role: "AXWebArea", url: "https://a.test/page", parent: 0),
            .init(role: "AXWebArea", url: "https://ads.test/frame", parent: 1),
            .init(role: "AXLink", url: "https://elsewhere.test", parent: 2),
        ])
        #expect(tree.url(document: "file:///Users/x/Notiz.txt", focused: 3) == "https://a.test/page")
    }

    @Test func pageURLOnlyHTTP() {
        let tree = FakeTree([.init(role: "AXWebArea", url: "about:blank"), .init(role: "AXGroup", parent: 0)])
        #expect(tree.url(focused: 1) == nil)
        #expect(tree.url(document: "javascript:alert(1)", focused: nil) == nil)
        #expect(FakeTree([.init(role: "AXWebArea", url: "chrome://settings")]).url(focused: 0) == nil)
    }

    @Test func pageURLWalksOnlyUpAndStops() {
        // Lange Kette ohne Webseite: höchstens maxParentSteps Elemente, nie der ganze Baum.
        let n = AXReader.maxParentSteps + 20
        let tree = FakeTree((0..<n).map { .init(role: "AXGroup", parent: $0 + 1 < n ? $0 + 1 : nil) })
        #expect(tree.url(focused: 0) == nil)
        #expect(tree.reads == AXReader.maxParentSteps)
        // Zeit abgelaufen: nichts mehr lesen.
        let late = FakeTree([.init(role: "AXWebArea", url: "https://a.test")])
        #expect(late.url(focused: 0, inTime: { false }) == nil)
        #expect(late.reads == 0)
        // Ohne Fokus und ohne Dokument: nil.
        #expect(FakeTree([]).url(focused: nil) == nil)
    }
}

import AppKit
import PDFKit
import XCTest
@testable import MacPDF

final class VectorMarkTests: XCTestCase {
    private var suite: UserDefaults!

    override func setUp() {
        super.setUp()
        suite = UserDefaults(suiteName: "MacPDFTests.VectorMarks")
        suite.removePersistentDomain(forName: "MacPDFTests.VectorMarks")
        SignatureLibrary.defaults = suite
        SignatureLibrary.all = []
    }

    override func tearDown() {
        suite.removePersistentDomain(forName: "MacPDFTests.VectorMarks")
        SignatureLibrary.defaults = .standard
        super.tearDown()
    }

    private func blankDocument() -> (PDFDocument, PDFPage) {
        let doc = PDFDocument()
        let page = PDFPage()
        page.setBounds(CGRect(x: 0, y: 0, width: 612, height: 792), for: .mediaBox)
        doc.insert(page, at: 0)
        return (doc, page)
    }

    private func sampleInk() -> SignatureInk {
        let stroke = (0...40).map { i -> InkPoint in
            let t = CGFloat(i) / 40
            return InkPoint(x: t * 3, y: 0.5 + 0.4 * sin(t * 12), w: 0.03)
        }
        return SignatureInk(strokes: [stroke], aspect: 3)
    }

    /// Dark pixels inside `rect` (page points) when the page is rendered at `scale`.
    private func inkPixels(in rect: CGRect, of page: PDFPage, scale: CGFloat = 4) -> Int {
        let box = page.bounds(for: .mediaBox)
        let width = Int(box.width * scale), height = Int(box.height * scale)
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return 0 }
        ctx.setFillColor(.white)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.scaleBy(x: scale, y: scale)
        page.draw(with: .mediaBox, to: ctx)
        guard let data = ctx.data else { return 0 }
        let pixels = data.bindMemory(to: UInt8.self, capacity: width * height * 4)
        var count = 0
        let x0 = max(Int(rect.minX * scale), 0), x1 = min(Int(rect.maxX * scale), width)
        let y0 = max(Int(rect.minY * scale), 0), y1 = min(Int(rect.maxY * scale), height)
        for y in y0..<y1 {
            let row = height - 1 - y // bitmap rows run top-down
            for x in x0..<x1 {
                let i = (row * width + x) * 4
                if Int(pixels[i]) + Int(pixels[i + 1]) + Int(pixels[i + 2]) < 300 { count += 1 }
            }
        }
        return count
    }

    func testPlacedMarksSaveWithTheirDrawingAndDesign() throws {
        let (doc, page) = blankDocument()
        let model = DocumentModel(pdf: doc)
        SignatureLibrary.add(sampleInk())
        let marks = [
            model.addStamp(at: CGPoint(x: 300, y: 600), on: page),
            model.addFillText(.date, at: CGPoint(x: 300, y: 400), on: page),
            try XCTUnwrap(model.placeSignature(at: CGPoint(x: 300, y: 200), on: page)),
        ]
        let live = marks.map { inkPixels(in: $0.bounds, of: page) }
        XCTAssertTrue(live.allSatisfy { $0 > 50 }, "Every mark should draw: \(live)")

        let data = try XCTUnwrap(doc.dataRepresentation())
        let reopened = try XCTUnwrap(PDFDocument(data: data)?.page(at: 0))
        for (mark, liveInk) in zip(marks, live) {
            let saved = try XCTUnwrap(reopened.annotations.first {
                $0.type == "Stamp" && abs($0.bounds.midY - mark.bounds.midY) < 0.5
            })
            XCTAssertEqual(saved.bounds.midX, mark.bounds.midX, accuracy: 0.5)
            XCTAssertEqual(VectorMark.spec(of: saved)?.kind, VectorMark.spec(of: mark)?.kind,
                           "Design data must survive saving so the mark can be resized later")
            // Same drawing after reopening: a broken appearance shows as a placeholder box with an X.
            let savedInk = inkPixels(in: saved.bounds, of: reopened)
            XCTAssertEqual(Double(savedInk), Double(liveInk), accuracy: Double(liveInk) * 0.2,
                           "\(VectorMark.spec(of: mark)?.kind.rawValue ?? "?") drew \(liveInk) px live but \(savedInk) after saving")
        }
    }

    func testResizingRedrawsMarkAtNewSizeAndUndoRestoresIt() throws {
        let (doc, page) = blankDocument()
        let model = DocumentModel(pdf: doc)
        let undo = UndoManager()
        model.undoManager = undo
        let stamp = model.addStamp(at: CGPoint(x: 300, y: 400), on: page)
        let original = stamp.bounds
        undo.endUndoGrouping(); undo.beginUndoGrouping()

        let smaller = CGRect(x: original.minX, y: original.minY, width: original.width / 2, height: original.height / 2)
        model.moveAnnotation(stamp, to: smaller)

        let resized = try XCTUnwrap(model.selectedAnnotation)
        XCTAssertFalse(page.annotations.contains { $0 === stamp })
        XCTAssertTrue(page.annotations.contains { $0 === resized })
        XCTAssertEqual(resized.bounds, smaller)
        XCTAssertEqual(VectorMark.spec(of: resized)?.stamp?.title, VectorMark.spec(of: stamp)?.stamp?.title)
        // Drawing stays inside the smaller box: nothing spills past it.
        let outside = CGRect(x: smaller.maxX + 1, y: smaller.minY, width: original.width, height: smaller.height)
        XCTAssertEqual(inkPixels(in: outside, of: page), 0)
        XCTAssertGreaterThan(inkPixels(in: smaller, of: page), 100)

        undo.endUndoGrouping()
        undo.undo()
        XCTAssertTrue(page.annotations.contains { $0 === stamp })
        XCTAssertEqual(stamp.bounds, original)
    }

    func testSignatureIsPlacedSelectedAndCanBeMoved() throws {
        let (doc, page) = blankDocument()
        let model = DocumentModel(pdf: doc)
        SignatureLibrary.add(sampleInk())

        let signature = try XCTUnwrap(model.placeSignature(at: CGPoint(x: 200, y: 200), on: page))
        XCTAssertTrue(model.selectedAnnotation === signature, "A new signature should be selected so it can be moved")
        XCTAssertTrue(signature.isStamp, "Signatures use the same move/resize handling as stamps")
        XCTAssertEqual(VectorMark.spec(of: signature)?.kind, .signature)
        XCTAssertEqual(signature.bounds.width / signature.bounds.height, 3, accuracy: 0.01)
        XCTAssertGreaterThan(inkPixels(in: signature.bounds, of: page), 50)

        let moved = signature.bounds.offsetBy(dx: 80, dy: 40)
        model.moveAnnotation(signature, to: moved)
        XCTAssertEqual(signature.bounds, moved)
        XCTAssertTrue(model.pdfView.stampAnnotation(at: CGPoint(x: moved.midX, y: moved.midY), on: page) === signature)
    }

    func testDatesAndChecksAreVectorMarks() throws {
        let (doc, page) = blankDocument()
        let model = DocumentModel(pdf: doc)
        let check = model.addFillText(.checkmark, at: CGPoint(x: 100, y: 100), on: page)
        XCTAssertEqual(VectorMark.spec(of: check)?.text, "✓")
        XCTAssertGreaterThan(inkPixels(in: check.bounds, of: page), 20)
    }

    func testSignatureLibraryMergeSkipsDuplicates() {
        let ink = sampleInk()
        XCTAssertEqual(SignatureLibrary.merge([ink]), 1)
        XCTAssertEqual(SignatureLibrary.merge([ink]), 0)
        XCTAssertEqual(SignatureLibrary.all.count, 1)
        XCTAssertEqual(SignatureLibrary.current?.id, ink.id)
    }

    /// PDF Expert archives `RDPDFInkSignature` objects: strokes of {x, y, width}, y measured from the
    /// top, x up to the aspect ratio, widths in points at a height of `pdfScale`.
    func testReadsPDFExpertSignatureArchive() throws {
        let archiver = NSKeyedArchiver(requiringSecureCoding: false)
        archiver.setClassName("RDPDFInkSignature", for: FakeExpertSignature.self)
        archiver.encode([FakeExpertSignature()], forKey: NSKeyedArchiveRootObjectKey)
        archiver.finishEncoding()

        let signatures = try PDFExpertSignatures.signatures(fromArchive: archiver.encodedData)
        let ink = try XCTUnwrap(signatures.first)
        XCTAssertEqual(ink.aspect, 2.5, accuracy: 0.001)
        XCTAssertEqual(ink.strokes.count, 1)
        XCTAssertEqual(ink.strokes[0][0].x, 0.5, accuracy: 0.001)
        XCTAssertEqual(ink.strokes[0][0].y, 0.75, accuracy: 0.001, "y is flipped to bottom-up")
        XCTAssertEqual(ink.strokes[0][0].w, 0.5 / 50, accuracy: 0.0001, "width becomes a fraction of the height")
    }

    func testMarksGetSharpOverlaysButHighlightsDoNot() {
        let (doc, page) = blankDocument()
        let model = DocumentModel(pdf: doc)
        let stamp = model.addStamp(at: CGPoint(x: 300, y: 400), on: page)
        XCTAssertTrue(MacPDFView.wantsSharpOverlay(stamp))
        let highlight = PDFAnnotation(bounds: CGRect(x: 50, y: 50, width: 100, height: 12), forType: .highlight, withProperties: nil)
        XCTAssertFalse(MacPDFView.wantsSharpOverlay(highlight))
        stamp.shouldDisplay = false
        XCTAssertFalse(MacPDFView.wantsSharpOverlay(stamp), "Hidden marks (being edited) are not covered")
    }
}

@objc(MacPDFTestsFakeExpertSignature)
private final class FakeExpertSignature: NSObject, NSCoding {
    override init() { super.init() }
    required init?(coder: NSCoder) { super.init() }

    func encode(with coder: NSCoder) {
        let points: [[String: Double]] = [["x": 0.5, "y": 0.25, "width": 0.5], ["x": 2.0, "y": 0.8, "width": 0.6]]
        coder.encode([points], forKey: "paths")
        coder.encode(50.0, forKey: "pdfScale")
        coder.encode(0.75, forKey: "width")
        coder.encode("{2.5, 1}", forKey: "size")
        coder.encode(NSColor.black, forKey: "color")
    }
}

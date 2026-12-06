import AppKit
import PDFKit

// MARK: - What a placed mark is

/// One point of a handwritten stroke. `x` runs 0…aspect and `y` 0…1 (bottom-up) across the
/// signature's box; `w` is the pen width as a fraction of the box height.
struct InkPoint: Codable, Equatable {
    var x: CGFloat
    var y: CGFloat
    var w: CGFloat

    // Stored as a compact [x, y, w] triple: signatures carry thousands of points.
    init(x: CGFloat, y: CGFloat, w: CGFloat) { self.x = x; self.y = y; self.w = w }

    init(from decoder: Decoder) throws {
        var c = try decoder.unkeyedContainer()
        x = try c.decode(CGFloat.self); y = try c.decode(CGFloat.self); w = try c.decode(CGFloat.self)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.unkeyedContainer()
        func r(_ v: CGFloat) -> Double { (Double(v) * 10_000).rounded() / 10_000 }
        try c.encode(r(x)); try c.encode(r(y)); try c.encode(r(w))
    }
}

/// A saved handwritten signature: variable-width strokes, so it draws as smoothly as PDF Expert's.
struct SignatureInk: Codable, Identifiable, Equatable {
    var id = UUID().uuidString
    var strokes: [[InkPoint]]
    /// Width ÷ height of the signature's box.
    var aspect: CGFloat
    var colorHex = "#0D1A40"

    var color: NSColor { NSColor(hex: colorHex) ?? .black }

    /// From the in-app pad: points in a top-left-origin canvas drawn with a fixed pen width.
    static func fromPad(_ strokes: [[CGPoint]], lineWidth: CGFloat) -> SignatureInk? {
        let all = strokes.flatMap { $0 }
        guard let minX = all.map(\.x).min(), let maxX = all.map(\.x).max(),
              let minY = all.map(\.y).min(), let maxY = all.map(\.y).max() else { return nil }
        let pad = lineWidth
        let box = CGRect(x: minX - pad, y: minY - pad, width: max(maxX - minX, 1) + 2 * pad,
                         height: max(maxY - minY, 1) + 2 * pad)
        let w = lineWidth / box.height
        let ink = strokes.filter { !$0.isEmpty }.map { stroke in
            stroke.map { InkPoint(x: ($0.x - box.minX) / box.height, y: 1 - ($0.y - box.minY) / box.height, w: w) }
        }
        return SignatureInk(strokes: ink, aspect: box.width / box.height)
    }
}

/// Everything needed to redraw a placed stamp, date/check mark or signature at any size.
/// Saved inside the annotation (/MacPDFSpec) so it can be resized after reopening the file.
struct MarkSpec: Codable {
    enum Kind: String, Codable { case stamp, fill, signature }
    var kind: Kind
    var stamp: StampItem?
    var text: String?
    var colorHex: String?
    var isDate: Bool?
    var ink: SignatureInk?

    static func stamp(_ item: StampItem) -> MarkSpec { MarkSpec(kind: .stamp, stamp: item) }
    static func fill(_ text: String, color: NSColor, isDate: Bool) -> MarkSpec {
        MarkSpec(kind: .fill, text: text, colorHex: color.hexString, isDate: isDate)
    }
    static func signature(_ ink: SignatureInk) -> MarkSpec { MarkSpec(kind: .signature, ink: ink) }

    var title: String {
        switch kind {
        case .stamp: stamp?.title ?? "Stamp"
        case .fill: text ?? ""
        case .signature: "Signature"
        }
    }
}

// MARK: - Drawing

/// Draws a mark into any rectangle. Layouts are designed at a natural size and scaled to the
/// rectangle, so a shrunken stamp keeps its text inside the box instead of clipping it.
enum MarkRenderer {
    static let signatureHeight: CGFloat = 54

    static func naturalSize(of spec: MarkSpec) -> CGSize {
        switch spec.kind {
        case .stamp:
            return spec.stamp.map(StampAnnotation.naturalSize(for:)) ?? CGSize(width: 200, height: 68)
        case .fill:
            let size = ((spec.text ?? "") as NSString).size(withAttributes: [.font: fillFont(spec, scale: 1)])
            return CGSize(width: size.width + 6, height: size.height + 6)
        case .signature:
            let aspect = max(spec.ink?.aspect ?? 3, 0.2)
            return CGSize(width: signatureHeight * aspect, height: signatureHeight)
        }
    }

    static func draw(_ spec: MarkSpec, in rect: CGRect) {
        let natural = naturalSize(of: spec)
        let scale = max(min(rect.width / max(natural.width, 1), rect.height / max(natural.height, 1)), 0.01)
        switch spec.kind {
        case .stamp:
            guard let item = spec.stamp else { return }
            switch item.style {
            case .boxed: drawBoxed(item, in: rect, scale: scale)
            case .tagArrow: drawTagArrow(item, in: rect, scale: scale)
            case .mark: drawCentered(item.title, font: .systemFont(ofSize: min(rect.width, rect.height) * 0.85, weight: .bold),
                                     color: item.primaryColor, in: rect)
            case .dateTime: drawDateTime(item, in: rect, scale: scale)
            case .plainText: drawCentered(item.title, font: .systemFont(ofSize: 20 * scale, weight: .bold),
                                          color: item.primaryColor, in: rect)
            }
        case .fill:
            drawCentered(spec.text ?? "", font: fillFont(spec, scale: scale),
                         color: spec.colorHex.flatMap(NSColor.init(hex:)) ?? .black, in: rect)
        case .signature:
            if let ink = spec.ink { drawSignature(ink, in: rect) }
        }
    }

    private static func fillFont(_ spec: MarkSpec, scale: CGFloat) -> NSFont {
        .systemFont(ofSize: ((spec.isDate ?? false) ? 15 : 24) * scale, weight: .bold)
    }

    private static func drawCentered(_ text: String, font: NSFont, color: NSColor, in rect: CGRect,
                                     kern: CGFloat = 0, dy: CGFloat = 0) {
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color, .kern: kern]
        let size = (text as NSString).size(withAttributes: attrs)
        (text as NSString).draw(at: CGPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2 + dy),
                                withAttributes: attrs)
    }

    private static func boxedFontSize(_ title: String) -> CGFloat {
        switch title.count {
        case ...6: 34
        case ...10: 28
        case ...15: 22
        default: 18
        }
    }

    private static func drawBoxed(_ item: StampItem, in rect: CGRect, scale s: CGFloat) {
        let line = 3.5 * s
        let box = rect.insetBy(dx: line / 2 + 0.5 * s, dy: line / 2 + 0.5 * s)
        let radius = min(13 * s, box.height / 2)
        let path = NSBezierPath(roundedRect: box, xRadius: radius, yRadius: radius)
        item.backgroundColor.setFill(); path.fill()
        item.primaryColor.setStroke(); path.lineWidth = line; path.stroke()
        drawCentered(item.title, font: .systemFont(ofSize: boxedFontSize(item.title) * s, weight: .black),
                     color: item.primaryColor, in: rect, kern: 2.2 * s, dy: 1 * s)
    }

    private static func drawTagArrow(_ item: StampItem, in rect: CGRect, scale s: CGFloat) {
        let arrow = 16 * s
        let r = rect.insetBy(dx: 1.5 * s, dy: 1.5 * s)
        let path = NSBezierPath()
        path.move(to: CGPoint(x: r.minX, y: r.minY))
        path.line(to: CGPoint(x: r.maxX - arrow, y: r.minY))
        path.line(to: CGPoint(x: r.maxX, y: r.midY))
        path.line(to: CGPoint(x: r.maxX - arrow, y: r.maxY))
        path.line(to: CGPoint(x: r.minX, y: r.maxY))
        path.close()
        item.backgroundColor.setFill(); path.fill()
        NSColor.black.withAlphaComponent(0.25).setStroke(); path.lineWidth = 1.2 * s; path.stroke()
        var textBox = r
        textBox.size.width -= arrow
        drawCentered(item.title, font: .systemFont(ofSize: 15 * s, weight: .black), color: item.primaryColor,
                     in: textBox, kern: 1.2 * s, dy: 0.5 * s)
    }

    private static func drawDateTime(_ item: StampItem, in rect: CGRect, scale s: CGFloat) {
        let line = 3 * s
        let box = rect.insetBy(dx: line / 2 + 0.5 * s, dy: line / 2 + 0.5 * s)
        let radius = min(12 * s, box.height / 2)
        let path = NSBezierPath(roundedRect: box, xRadius: radius, yRadius: radius)
        item.backgroundColor.setFill(); path.fill()
        item.primaryColor.setStroke(); path.lineWidth = line; path.stroke()

        let titleAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 22 * s, weight: .black), .foregroundColor: item.primaryColor, .kern: 1.8 * s,
        ]
        let title = item.title as NSString
        let titleSize = title.size(withAttributes: titleAttrs)
        title.draw(at: CGPoint(x: rect.midX - titleSize.width / 2, y: rect.midY + 1 * s), withAttributes: titleAttrs)

        let subtitle = (item.subtitle ?? StampCatalog.dynamicDateString()) as NSString
        let subAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11 * s, weight: .bold), .foregroundColor: item.primaryColor,
        ]
        let subSize = subtitle.size(withAttributes: subAttrs)
        subtitle.draw(at: CGPoint(x: rect.midX - subSize.width / 2, y: rect.midY - subSize.height - 2 * s),
                      withAttributes: subAttrs)
    }

    /// Variable-width strokes, smoothed through the midpoints between samples, with round caps.
    static func drawSignature(_ ink: SignatureInk, in rect: CGRect) {
        let height = min(rect.height, rect.width / max(ink.aspect, 0.01))
        let origin = CGPoint(x: rect.midX - ink.aspect * height / 2, y: rect.midY - height / 2)
        func pt(_ p: InkPoint) -> CGPoint { CGPoint(x: origin.x + p.x * height, y: origin.y + p.y * height) }
        func mid(_ a: CGPoint, _ b: CGPoint) -> CGPoint { CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2) }

        ink.color.setStroke()
        ink.color.setFill()
        for stroke in ink.strokes where !stroke.isEmpty {
            if stroke.count == 1 {
                let p = pt(stroke[0]), r = max(stroke[0].w * height / 2, 0.2)
                NSBezierPath(ovalIn: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r)).fill()
                continue
            }
            let points = stroke.map(pt)
            var start = points[0]
            for i in 1..<points.count {
                let end = i == points.count - 1 ? points[i] : mid(points[i], points[i + 1])
                let path = NSBezierPath()
                path.move(to: start)
                if i == points.count - 1 {
                    path.line(to: end)
                } else {
                    path.curve(to: end, controlPoint1: points[i], controlPoint2: points[i])
                }
                path.lineWidth = max((stroke[i - 1].w + stroke[i].w) / 2 * height, 0.25)
                path.lineCapStyle = .round
                path.lineJoinStyle = .round
                path.stroke()
                start = end
            }
        }
    }

    /// A small picture of a signature for menus.
    /// Drawn as a template image so menus tint it to their text color (dark ink vanished on a
    /// dark menu).
    static func thumbnail(of ink: SignatureInk, height: CGFloat = 28) -> NSImage {
        let size = NSSize(width: min(max(ink.aspect, 1) * height, height * 5), height: height)
        var black = ink
        black.colorHex = "#000000"
        let image = NSImage(size: size, flipped: false) { rect in
            drawSignature(black, in: rect.insetBy(dx: 2, dy: 2))
            return true
        }
        image.isTemplate = true
        return image
    }
}

// MARK: - Annotations

/// A stamp, date/check mark or signature, drawn from its `MarkSpec`. PDFKit writes this drawing into
/// the saved file as a vector appearance, so other apps show it too. On screen PDFKit only shows a
/// low-resolution cache of any annotation, so MacPDFView covers marks with sharp overlays
/// (see `MarkOverlayView`).
final class MarkPainter: PDFAnnotation {
    var spec: MarkSpec

    init(spec: MarkSpec, bounds: CGRect) {
        self.spec = spec
        super.init(bounds: bounds, forType: .stamp, withProperties: nil)
        contents = spec.title
    }

    required init?(coder: NSCoder) {
        spec = MarkSpec(kind: .fill, text: "")
        super.init(coder: coder)
    }

    /// PDFKit's own copy skips Swift's initializers and would leave `spec` empty.
    override func copy(with zone: NSZone? = nil) -> Any {
        VectorMark.make(spec, in: bounds)
    }

    override func draw(with box: PDFDisplayBox, in context: CGContext) {
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        MarkRenderer.draw(spec, in: bounds)
        NSGraphicsContext.restoreGraphicsState()
    }
}

/// Creates and identifies MacPDF's marks. The design (`MarkSpec`) is saved inside the annotation
/// so a mark can be redrawn at a new size, even after the file is reopened.
enum VectorMark {
    static let specKey = PDFAnnotationKey(rawValue: "/MacPDFSpec")

    static func make(_ spec: MarkSpec, in bounds: CGRect) -> PDFAnnotation {
        let annotation = MarkPainter(spec: spec, bounds: bounds)
        annotation.contents = spec.title
        annotation.tag = .stamp
        if let data = try? JSONEncoder().encode(spec), let json = String(data: data, encoding: .utf8) {
            annotation.setValue(json, forAnnotationKey: specKey)
        }
        return annotation
    }

    /// Centered on `center` at the mark's natural size.
    static func make(_ spec: MarkSpec, centeredAt center: CGPoint) -> PDFAnnotation {
        let size = MarkRenderer.naturalSize(of: spec)
        return make(spec, in: CGRect(x: center.x - size.width / 2, y: center.y - size.height / 2,
                                     width: size.width, height: size.height))
    }

    static func spec(of annotation: PDFAnnotation) -> MarkSpec? {
        if let painter = annotation as? MarkPainter { return painter.spec }
        guard let json = annotation.value(forAnnotationKey: specKey) as? String else { return nil }
        return try? JSONDecoder().decode(MarkSpec.self, from: Data(json.utf8))
    }

    /// A copy for another page, rebuilt from the mark's design.
    static func duplicate(_ annotation: PDFAnnotation) -> PDFAnnotation? {
        if let spec = spec(of: annotation) { return make(spec, in: annotation.bounds) }
        return annotation.copy() as? PDFAnnotation
    }

    /// Rebuilds the marks on a page made by copying another one, so they stay live marks.
    static func rebuildMarks(on page: PDFPage) {
        for annotation in page.annotations {
            guard let spec = spec(of: annotation) else { continue }
            let fresh = make(spec, in: annotation.bounds)
            page.removeAnnotation(annotation)
            page.addAnnotation(fresh)
        }
    }
}

// MARK: - Saved signatures

enum SignatureLibrary {
    /// Swapped out by tests so they never touch the user's saved signatures.
    static var defaults = UserDefaults.standard
    private static let key = "MacPDF.signatures"
    private static let currentKey = "MacPDF.signature.current"
    private static let legacyKey = "MacPDF.signature"

    static var all: [SignatureInk] {
        get {
            if let data = defaults.data(forKey: key), let list = try? JSONDecoder().decode([SignatureInk].self, from: data) {
                return list
            }
            // The single signature saved by earlier versions.
            if let legacy = Signature.saved, let ink = SignatureInk.fromPad(legacy.strokes, lineWidth: 2.5) {
                return [ink]
            }
            return []
        }
        set {
            defaults.set(try? JSONEncoder().encode(newValue), forKey: key)
        }
    }

    static var current: SignatureInk? {
        let list = all
        let id = defaults.string(forKey: currentKey)
        return list.first { $0.id == id } ?? list.first
    }

    static func select(_ id: String) {
        defaults.set(id, forKey: currentKey)
    }

    static func add(_ ink: SignatureInk) {
        var list = all
        list.insert(ink, at: 0)
        all = list
        select(ink.id)
    }

    static func remove(_ id: String) {
        all = all.filter { $0.id != id }
    }

    /// Adds signatures that aren't already saved (same strokes). Returns how many were new.
    @discardableResult
    static func merge(_ incoming: [SignatureInk]) -> Int {
        var list = all
        // Compare as stored (points are rounded when saved).
        func stored(_ ink: SignatureInk) -> [[InkPoint]] {
            (try? JSONDecoder().decode(SignatureInk.self, from: JSONEncoder().encode(ink)))?.strokes ?? ink.strokes
        }
        let saved = list.map(stored)
        let fresh = incoming.filter { !saved.contains(stored($0)) }
        list.append(contentsOf: fresh)
        all = list
        if defaults.string(forKey: currentKey) == nil, let first = list.first { select(first.id) }
        return fresh.count
    }
}

// MARK: - PDF Expert import

/// Reads the handwritten signatures PDF Expert keeps in its preferences (`myInkSignatures`).
enum PDFExpertSignatures {
    static let preferencesName = "com.readdle.PDFExpert-Mac.plist"

    /// The user's real ~/Library/Preferences (the sandbox's home is the app container).
    static var preferencesFolder: URL {
        let home = getpwuid(getuid()).flatMap { String(validatingUTF8: $0.pointee.pw_dir) } ?? NSHomeDirectory()
        return URL(fileURLWithPath: home).appendingPathComponent("Library/Preferences", isDirectory: true)
    }

    static func signatures(fromPreferences url: URL) throws -> [SignatureInk] {
        let plist = try PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil)
        guard let archive = (plist as? [String: Any])?["myInkSignatures"] as? Data else {
            throw CocoaError(.fileReadCorruptFile, userInfo: [NSLocalizedDescriptionKey: "No PDF Expert signatures were found in that file."])
        }
        return try signatures(fromArchive: archive)
    }

    static func signatures(fromArchive data: Data) throws -> [SignatureInk] {
        let unarchiver = try NSKeyedUnarchiver(forReadingFrom: data)
        unarchiver.requiresSecureCoding = false
        unarchiver.setClass(ExpertInkSignature.self, forClassName: "RDPDFInkSignature")
        unarchiver.setClass(NSColor.self, forClassName: "RDCPColor")
        let root = unarchiver.decodeObject(forKey: NSKeyedArchiveRootObjectKey)
        unarchiver.finishDecoding()
        return ((root as? [Any]) ?? []).compactMap { ($0 as? ExpertInkSignature)?.ink }
    }
}

/// Decodes PDF Expert's `RDPDFInkSignature`: strokes of {x, y, width} points, x in 0…aspect and
/// y in 0…1 from the top, with pen widths in points at a height of `pdfScale` points.
@objc(MacPDFExpertInkSignature)
private final class ExpertInkSignature: NSObject, NSCoding {
    let ink: SignatureInk?

    init?(coder: NSCoder) {
        let paths = coder.decodeObject(forKey: "paths") as? [[[String: Any]]] ?? []
        let pdfScale = max(coder.decodeDouble(forKey: "pdfScale"), 1)
        let size = (coder.decodeObject(forKey: "size") as? String).map(NSSizeFromString) ?? .zero
        let color = (coder.decodeObject(forKey: "color") as? NSColor)?.usingColorSpace(.sRGB)
        func number(_ any: Any?) -> CGFloat { CGFloat((any as? NSNumber)?.doubleValue ?? 0) }
        let strokes = paths.map { stroke in
            stroke.map { p in InkPoint(x: number(p["x"]), y: 1 - number(p["y"]), w: number(p["width"]) / CGFloat(pdfScale)) }
        }.filter { !$0.isEmpty }
        let aspect = size.height > 0 ? size.width / size.height : (strokes.flatMap { $0 }.map(\.x).max() ?? 3)
        ink = strokes.isEmpty ? nil : SignatureInk(strokes: strokes, aspect: aspect, colorHex: color?.hexString ?? "#000000")
        super.init()
    }

    func encode(with coder: NSCoder) {}
}

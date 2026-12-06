import AppKit
import PDFKit

/// Vector-drawn Stamp Annotation rendered with high-DPI clarity matching PDF Expert.
final class StampAnnotation: PDFAnnotation {
    var stampItem: StampItem

    init(item: StampItem, center: CGPoint) {
        self.stampItem = item
        let bounds = Self.computeBounds(for: item, at: center)
        super.init(bounds: bounds, forType: .stamp, withProperties: nil)
        self.contents = item.title
        self.tag = .stamp
    }

    required init?(coder: NSCoder) {
        self.stampItem = StampCatalog.standardStamps[0]
        super.init(coder: coder)
    }

    /// PDFKit copies annotations (page copies, the redaction burn) through Objective-C, which skips
    /// Swift's initializers and leaves `stampItem` empty: drawing that copy crashed the app.
    /// Build the copy through the real initializer instead.
    override func copy(with zone: NSZone? = nil) -> Any {
        let copy = StampAnnotation(item: stampItem, center: .zero)
        copy.bounds = bounds
        copy.contents = contents
        copy.tag = tag
        return copy
    }

    private static func computeBounds(for item: StampItem, at point: CGPoint) -> CGRect {
        switch item.style {
        case .boxed:
            let fontSize: CGFloat
            if item.title.count <= 6 {
                fontSize = 34
            } else if item.title.count <= 10 {
                fontSize = 28
            } else if item.title.count <= 15 {
                fontSize = 22
            } else {
                fontSize = 18
            }
            let font = NSFont.systemFont(ofSize: fontSize, weight: .black)
            let str = NSAttributedString(string: item.title, attributes: [.font: font, .kern: 2.2])
            let size = str.size()
            let w = max(size.width + 48, 200)
            let h: CGFloat = item.title.count <= 10 ? 68 : 58
            return CGRect(x: point.x - w / 2, y: point.y - h / 2, width: w, height: h)

        case .tagArrow:
            let font = NSFont.systemFont(ofSize: 15, weight: .black)
            let size = (item.title as NSString).size(withAttributes: [.font: font])
            let w = max(size.width + 48, 150)
            let h: CGFloat = 42
            return CGRect(x: point.x - w / 2, y: point.y - h / 2, width: w, height: h)

        case .mark:
            let size: CGFloat = 56
            return CGRect(x: point.x - size / 2, y: point.y - size / 2, width: size, height: size)

        case .dateTime:
            let w: CGFloat = 190
            let h: CGFloat = 64
            return CGRect(x: point.x - w / 2, y: point.y - h / 2, width: w, height: h)

        case .plainText:
            let font = NSFont.systemFont(ofSize: 22, weight: .bold)
            let size = (item.title as NSString).size(withAttributes: [.font: font])
            let w = size.width + 24
            let h = size.height + 12
            return CGRect(x: point.x - w / 2, y: point.y - h / 2, width: w, height: h)
        }
    }

    /// The stamp's size before any resizing.
    static func naturalSize(for item: StampItem) -> CGSize {
        computeBounds(for: item, at: .zero).size
    }

    override func draw(with box: PDFDisplayBox, in context: CGContext) {
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        MarkRenderer.draw(.stamp(stampItem), in: bounds)
        NSGraphicsContext.restoreGraphicsState()
    }
}

/// Vector-drawn fill text annotation for Date, Checkmark, and Cross tool marks,
/// rendered with full antialiasing and font smoothing so it is completely crisp.
final class VectorFillAnnotation: PDFAnnotation {
    var text: String
    var textColor: NSColor
    var isDate: Bool

    init(text: String, textColor: NSColor, at point: CGPoint, isDate: Bool) {
        self.text = text
        self.textColor = textColor
        self.isDate = isDate
        let font = NSFont.systemFont(ofSize: isDate ? 15 : 24, weight: isDate ? .bold : .bold)
        let size = (text as NSString).size(withAttributes: [.font: font])
        let bounds = CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2,
                            width: size.width + 6, height: size.height + 6)
        super.init(bounds: bounds, forType: .stamp, withProperties: nil)
        self.contents = text
    }

    required init?(coder: NSCoder) {
        self.text = ""
        self.textColor = .black
        self.isDate = false
        super.init(coder: coder)
    }

    /// See `StampAnnotation.copy(with:)`: PDFKit's own copy would leave `text` empty.
    override func copy(with zone: NSZone? = nil) -> Any {
        let copy = VectorFillAnnotation(text: text, textColor: textColor, at: .zero, isDate: isDate)
        copy.bounds = bounds
        copy.contents = contents
        copy.tag = tag
        return copy
    }

    override func draw(with box: PDFDisplayBox, in context: CGContext) {
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        MarkRenderer.draw(.fill(text, color: textColor, isDate: isDate), in: bounds)
        NSGraphicsContext.restoreGraphicsState()
    }
}

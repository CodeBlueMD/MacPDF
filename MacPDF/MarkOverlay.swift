import AppKit
import PDFKit

/// PDFKit shows annotations on screen from a low-resolution cache, so stamps, signatures, pen strokes
/// and text boxes look blocky when zoomed (page text stays sharp). Each of these gets a thin view
/// on top that redraws that small region of the page, annotations included, at full screen
/// resolution. The file itself is unchanged: this only affects what is shown.
final class MarkOverlayView: NSView {
    weak var page: PDFPage?
    /// The region of the page this view shows, in page space.
    var pageRect: CGRect = .zero

    override var isOpaque: Bool { true }

    /// Never takes clicks: the page view underneath handles them.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let page, let ctx = NSGraphicsContext.current?.cgContext,
              pageRect.width > 0, pageRect.height > 0 else { return }
        ctx.saveGState()
        if isFlipped {
            ctx.translateBy(x: 0, y: bounds.height)
            ctx.scaleBy(x: 1, y: -1)
        }
        ctx.scaleBy(x: bounds.width / pageRect.width, y: bounds.height / pageRect.height)
        ctx.translateBy(x: -pageRect.minX, y: -pageRect.minY)
        ctx.clip(to: pageRect)
        ctx.setFillColor(NSColor.white.cgColor)
        ctx.fill(pageRect)
        // `draw(with:to:)` puts the box's corner at the origin; shift so page coordinates line up.
        let box = page.bounds(for: .cropBox)
        ctx.translateBy(x: box.minX, y: box.minY)
        ctx.interpolationQuality = .high
        page.draw(with: .cropBox, to: ctx)
        ctx.restoreGState()
    }
}

extension MacPDFView {
    /// Annotation kinds PDFKit draws blurry that are worth redrawing sharply. Markup over text
    /// (highlight, underline) and form fields are left to PDFKit.
    static func wantsSharpOverlay(_ annotation: PDFAnnotation) -> Bool {
        guard annotation.shouldDisplay, annotation.tag != .redaction else { return false }
        switch annotation.type ?? "" {
        case "Stamp", "Ink", "FreeText", "Square", "Circle", "Line", "Polygon", "PolyLine": return true
        default: return false
        }
    }

    /// Adds, moves or removes the sharp overlays for the annotations on the visible pages.
    func refreshMarkOverlays() {
        guard let documentView, document != nil else {
            markOverlays.values.forEach { $0.removeFromSuperview() }
            markOverlays = [:]
            return
        }
        let firstOther = documentView.subviews.first { !($0 is MarkOverlayView) }
        var seen = Set<ObjectIdentifier>()
        // Cover PDFKit's blurred edge too: a couple of screen pixels around the annotation.
        let pad = max(1.5, 3 / max(scaleFactor, 0.1))
        for page in visiblePages where page.rotation == 0 {
            for annotation in page.annotations where Self.wantsSharpOverlay(annotation) {
                let id = ObjectIdentifier(annotation)
                seen.insert(id)
                let pageRect = annotation.bounds.insetBy(dx: -pad, dy: -pad)
                let frame = documentView.convert(convert(pageRect, from: page), from: self)
                let overlay: MarkOverlayView
                if let existing = markOverlays[id] {
                    overlay = existing
                } else {
                    overlay = MarkOverlayView(frame: frame)
                    // Below the selection boxes and text editors that also live in the document view.
                    documentView.addSubview(overlay, positioned: .below, relativeTo: firstOther)
                    markOverlays[id] = overlay
                }
                overlay.page = page
                overlay.pageRect = pageRect
                if overlay.frame != frame { overlay.frame = frame }
                overlay.needsDisplay = true
            }
        }
        for (id, overlay) in markOverlays where !seen.contains(id) {
            overlay.removeFromSuperview()
            markOverlays[id] = nil
        }
    }

    override func annotationsChanged(on page: PDFPage) {
        super.annotationsChanged(on: page)
        refreshMarkOverlays()
    }
}

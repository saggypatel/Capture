import AppKit
import CoreImage
import CoreText
import UniformTypeIdentifiers

/// Tools available in the Capture Studio editor.
enum AnnotationTool: String, CaseIterable {
    case select, pen, highlighter, arrow, rectangle, ellipse, text, blur, pixelate, eyedropper

    var title: String {
        switch self {
        case .select: "Select"
        case .pen: "Pen"
        case .highlighter: "Highlight"
        case .arrow: "Arrow"
        case .rectangle: "Rectangle"
        case .ellipse: "Ellipse"
        case .text: "Text"
        case .blur: "Blur redaction"
        case .pixelate: "Pixelate redaction"
        case .eyedropper: "Eyedropper"
        }
    }

    var symbol: String {
        switch self {
        case .select: "cursorarrow"
        case .pen: "pencil.tip.crop.circle"
        case .highlighter: "highlighter"
        case .arrow: "arrow.up.right"
        case .rectangle: "rectangle"
        case .ellipse: "oval"
        case .text: "textformat"
        case .blur: "eye.slash"
        case .pixelate: "square.grid.3x3"
        case .eyedropper: "eyedropper"
        }
    }

    var key: String {
        switch self {
        case .select: "v"
        case .pen: "p"
        case .highlighter: "h"
        case .arrow: "a"
        case .rectangle: "r"
        case .ellipse: "o"
        case .text: "t"
        case .blur: "b"
        case .pixelate: "m"
        case .eyedropper: "i"
        }
    }
}

/// The background/presentation used by the live canvas and exported image.
enum StudioBackground: Int, CaseIterable {
    case studio, white, black, original

    var title: String {
        switch self {
        case .studio: "Studio"
        case .white: "White"
        case .black: "Black"
        case .original: "Original"
        }
    }
}

/// Shared image pipeline for the canvas and PNG export. Annotation geometry is stored in
/// normalized image coordinates, so resizing the editor never changes where marks land.
enum CaptureRenderer {
    private static let imageContext = CIContext(options: [.useSoftwareRenderer: false])

    static func renderContent(_ image: CGImage, actions: [AnnotationAction]) -> CGImage? {
        let width = image.width
        let height = image.height
        let imageBounds = CGRect(x: 0, y: 0, width: width, height: height)
        var renderedImage = image

        // Redactions are actual image filters, not opaque placeholder boxes. Apply them
        // in order to the current image, then draw the remaining vector marks above it.
        for action in actions where action.kind == .blur || action.kind == .pixelate {
            let region = action.pixelRect(width: width, height: height).integral.intersection(imageBounds)
            guard region.width >= 2, region.height >= 2 else { continue }
            let input = CIImage(cgImage: renderedImage)
            let filterName = action.kind == .blur ? "CIGaussianBlur" : "CIPixellate"
            guard let filter = CIFilter(name: filterName) else { continue }
            filter.setValue(input, forKey: kCIInputImageKey)
            if action.kind == .blur {
                filter.setValue(12.0, forKey: kCIInputRadiusKey)
            } else {
                filter.setValue(16.0, forKey: kCIInputScaleKey)
                filter.setValue(CIVector(x: region.midX, y: region.midY), forKey: kCIInputCenterKey)
            }
            guard let output = filter.outputImage?.cropped(to: region),
                  let effect = imageContext.createCGImage(output, from: region),
                  let context = makeBitmapContext(width: width, height: height) else { continue }
            context.draw(renderedImage, in: imageBounds)
            context.saveGState()
            context.clip(to: region)
            context.draw(effect, in: region)
            context.restoreGState()
            renderedImage = context.makeImage() ?? renderedImage
        }

        guard let context = makeBitmapContext(width: width, height: height) else { return nil }
        context.draw(renderedImage, in: imageBounds)
        for action in actions where action.kind != .blur && action.kind != .pixelate && action.kind != .privacyRedaction {
            action.draw(in: context, targetRect: imageBounds)
        }
        guard let annotatedImage = context.makeImage() else { return nil }

        // Flatten masks last so marks or text cannot cover them. This is also the same
        // opaque-pixel redactor exercised by the Privacy Pass tests.
        let masks = actions.filter { $0.kind == .privacyRedaction }.map { action in
            PrivacyFinding(bounds: CGRect(x: min(action.start.x, action.end.x),
                                          y: min(action.start.y, action.end.y),
                                          width: abs(action.end.x - action.start.x),
                                          height: abs(action.end.y - action.start.y)),
                           categories: [], confidence: 1)
        }
        return masks.isEmpty ? annotatedImage : (PrivacyRedactor.apply(masks, to: annotatedImage) ?? annotatedImage)
    }

    static func renderExport(_ image: CGImage, background: StudioBackground, paletteImage: CGImage? = nil) -> Data? {
        guard background != .original else { return ImageUtils.pngData(from: image) }
        let padding = max(48, Int((Double(min(image.width, image.height)) * 0.075).rounded()))
        let width = image.width + padding * 2
        let height = image.height + padding * 2
        guard let context = makeBitmapContext(width: width, height: height) else { return nil }
        let canvas = CGRect(x: 0, y: 0, width: width, height: height)
        drawBackground(background, image: paletteImage ?? image, in: canvas, context: context)
        drawCard(image, in: CGRect(x: padding, y: padding, width: image.width, height: image.height), context: context)
        guard let output = context.makeImage() else { return nil }
        return ImageUtils.pngData(from: output)
    }

    static func drawBackground(_ style: StudioBackground, image: CGImage?, in rect: CGRect, context: CGContext) {
        switch style {
        case .original:
            context.setFillColor(NSColor(calibratedWhite: 0.105, alpha: 1).cgColor)
            context.fill(rect)
        case .white:
            context.setFillColor(NSColor.white.cgColor)
            context.fill(rect)
        case .black:
            context.setFillColor(NSColor.black.cgColor)
            context.fill(rect)
        case .studio:
            let hue = image.map(adaptiveHue(for:)) ?? 0.64
            let colors = [
                NSColor(calibratedHue: hue, saturation: 0.42, brightness: 0.24, alpha: 1).cgColor,
                NSColor(calibratedHue: (hue + 0.12).truncatingRemainder(dividingBy: 1), saturation: 0.48, brightness: 0.105, alpha: 1).cgColor,
            ] as CFArray
            guard let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1]) else { return }
            context.drawLinearGradient(gradient,
                                       start: CGPoint(x: rect.minX, y: rect.maxY),
                                       end: CGPoint(x: rect.maxX, y: rect.minY),
                                       options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        }
    }

    static func drawCard(_ image: CGImage, in rect: CGRect, context: CGContext) {
        let radius = min(14, min(rect.width, rect.height) * 0.025)
        let path = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        context.saveGState()
        context.addPath(path)
        context.setShadow(offset: CGSize(width: 0, height: -9), blur: 24, color: NSColor.black.withAlphaComponent(0.46).cgColor)
        context.setFillColor(NSColor.black.cgColor)
        context.fillPath()
        context.restoreGState()

        context.saveGState()
        context.addPath(path)
        context.clip()
        context.interpolationQuality = .high
        context.draw(image, in: rect)
        context.restoreGState()
    }

    private static func adaptiveHue(for image: CGImage) -> CGFloat {
        var pixel = [UInt8](repeating: 0, count: 4)
        guard let context = CGContext(data: &pixel, width: 1, height: 1,
                                      bitsPerComponent: 8, bytesPerRow: 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue) else { return 0.64 }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let color = NSColor(srgbRed: CGFloat(pixel[0]) / 255,
                            green: CGFloat(pixel[1]) / 255,
                            blue: CGFloat(pixel[2]) / 255,
                            alpha: 1)
        var hue: CGFloat = 0.64
        var saturation: CGFloat = 0
        var brightness: CGFloat = 0
        var alpha: CGFloat = 1
        _ = color.usingColorSpace(.deviceRGB)?.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha)
        return hue
    }

    private static func makeBitmapContext(width: Int, height: Int) -> CGContext? {
        guard width > 0, height > 0 else { return nil }
        return CGContext(data: nil, width: width, height: height,
                         bitsPerComponent: 8, bytesPerRow: width * 4,
                         space: CGColorSpaceCreateDeviceRGB(),
                         bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue)
    }
}

final class AnnotationView: NSView {
    var baseImage: CGImage? {
        didSet { invalidateRenderedImage(); needsDisplay = true }
    }
    var tool: AnnotationTool = .select {
        didSet { if oldValue != tool { onToolChanged?(tool) } }
    }
    var strokeColor: NSColor = .systemRed
    var strokeWidth: CGFloat = 3
    var backgroundStyle: StudioBackground = .studio { didSet { needsDisplay = true } }
    var onToolChanged: ((AnnotationTool) -> Void)?

    private var actions: [AnnotationAction] = []
    private var redoActions: [AnnotationAction] = []
    private var inProgress: AnnotationAction?
    private var isDragging = false
    private var renderedImage: CGImage?
    private var inlineTextField: InlineTextField?
    private var privacyPreviewFindings: [PrivacyFinding] = []
    private(set) var contentRevision: UInt64 = 0

    override var isFlipped: Bool { false }
    override var acceptsFirstResponder: Bool { true }

    private var fittedImageRect: CGRect {
        guard let image = baseImage, bounds.width > 0, bounds.height > 0 else { return bounds }
        let available = CGRect(x: bounds.minX + 38, y: bounds.minY + 72,
                               width: max(1, bounds.width - 76), height: max(1, bounds.height - 112))
        let scale = min(available.width / CGFloat(image.width), available.height / CGFloat(image.height))
        let size = CGSize(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
        return CGRect(x: available.midX - size.width / 2,
                      y: available.midY - size.height / 2,
                      width: size.width, height: size.height)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        CaptureRenderer.drawBackground(backgroundStyle, image: baseImage, in: bounds, context: context)
        guard baseImage != nil, let renderedImage = renderedContent else { return }
        let imageRect = fittedImageRect
        CaptureRenderer.drawCard(renderedImage, in: imageRect, context: context)
        for finding in privacyPreviewFindings {
            let rect = CGRect(x: imageRect.minX + finding.bounds.minX * imageRect.width,
                              y: imageRect.minY + finding.bounds.minY * imageRect.height,
                              width: finding.bounds.width * imageRect.width,
                              height: finding.bounds.height * imageRect.height)
            context.saveGState()
            context.setFillColor(NSColor.systemOrange.withAlphaComponent(0.22).cgColor)
            context.fill(rect)
            context.setStrokeColor(NSColor.systemOrange.cgColor)
            context.setLineWidth(2)
            context.setLineDash(phase: 0, lengths: [5, 3])
            context.stroke(rect)
            context.restoreGState()
        }
        if let inProgress {
            if inProgress.kind == .blur || inProgress.kind == .pixelate {
                let rect = inProgress.pixelRect(width: max(1, Int(imageRect.width)), height: max(1, Int(imageRect.height)))
                let previewRect = CGRect(x: imageRect.minX + rect.minX, y: imageRect.minY + rect.minY,
                                         width: rect.width, height: rect.height)
                context.saveGState()
                context.setFillColor(NSColor.systemOrange.withAlphaComponent(0.22).cgColor)
                context.fill(previewRect)
                context.setStrokeColor(NSColor.white.withAlphaComponent(0.92).cgColor)
                context.setLineWidth(1.5)
                context.stroke(previewRect)
                context.restoreGState()
            } else {
                inProgress.draw(in: context, targetRect: imageRect)
            }
        }
    }

    private var renderedContent: CGImage? {
        if let renderedImage { return renderedImage }
        guard let baseImage, let rendered = CaptureRenderer.renderContent(baseImage, actions: actions) else { return nil }
        renderedImage = rendered
        return rendered
    }

    private func invalidateRenderedImage() {
        renderedImage = nil
        contentRevision &+= 1
    }

    func undo() {
        guard let action = actions.popLast() else { return }
        redoActions.append(action)
        invalidateRenderedImage()
        needsDisplay = true
    }

    func redo() {
        guard let action = redoActions.popLast() else { return }
        actions.append(action)
        invalidateRenderedImage()
        needsDisplay = true
    }

    func clearAnnotations() {
        inlineTextField?.onCancel?()
        actions.removeAll()
        redoActions.removeAll()
        inProgress = nil
        privacyPreviewFindings.removeAll()
        invalidateRenderedImage()
        needsDisplay = true
    }

    func setPrivacyPreviewFindings(_ findings: [PrivacyFinding]) {
        privacyPreviewFindings = findings
        needsDisplay = true
    }

    func commitInlineText() {
        if let inlineTextField { inlineTextField.onCommit?(inlineTextField.stringValue) }
    }

    func flattenedContentImage() -> CGImage? {
        commitInlineText()
        return renderedContent
    }

    func addPrivacyRedactions(_ findings: [PrivacyFinding]) {
        guard !findings.isEmpty else { return }
        for finding in findings {
            let rect = finding.bounds.standardized.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
            guard !rect.isNull, rect.width > 0, rect.height > 0 else { continue }
            actions.append(AnnotationAction(kind: .privacyRedaction,
                                            start: NSPoint(x: rect.minX, y: rect.minY),
                                            end: NSPoint(x: rect.maxX, y: rect.maxY),
                                            color: .black, width: 0))
        }
        redoActions.removeAll()
        privacyPreviewFindings.removeAll()
        invalidateRenderedImage()
        needsDisplay = true
    }

    func renderedData() -> Data? {
        commitInlineText()
        guard let renderedContent else { return nil }
        return CaptureRenderer.renderExport(renderedContent, background: backgroundStyle, paletteImage: baseImage)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        if let inlineTextField { inlineTextField.onCommit?(inlineTextField.stringValue) }
        guard let baseImage else { return }
        let point = convert(event.locationInWindow, from: nil)
        let imageRect = fittedImageRect
        guard imageRect.contains(point) else { return }
        let normalized = normalizedPoint(point, in: imageRect)

        if tool == .eyedropper {
            sampleColor(at: normalized, image: baseImage)
            tool = .select
            return
        }
        if tool == .text {
            beginInlineText(at: point, normalized: normalized)
            return
        }
        guard let action = action(for: normalized, imageRect: imageRect) else { return }
        isDragging = true
        inProgress = action
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard isDragging, var action = inProgress else { return }
        action.end = normalizedPoint(clampedPoint(convert(event.locationInWindow, from: nil)), in: fittedImageRect)
        if action.kind == .pen || action.kind == .highlighter { action.points.append(action.end) }
        inProgress = action
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard isDragging, var action = inProgress else { return }
        action.end = normalizedPoint(clampedPoint(convert(event.locationInWindow, from: nil)), in: fittedImageRect)
        if action.points.count >= 2 || distance(action.start, action.end) > 0.002 {
            actions.append(action)
            redoActions.removeAll()
            invalidateRenderedImage()
        }
        inProgress = nil
        isDragging = false
        needsDisplay = true
    }

    private func action(for point: NSPoint, imageRect: CGRect) -> AnnotationAction? {
        let width = strokeWidth / max(imageRect.height, 1)
        switch tool {
        case .pen:
            return AnnotationAction(kind: .pen, start: point, end: point, points: [point], color: strokeColor, width: width)
        case .highlighter:
            return AnnotationAction(kind: .highlighter, start: point, end: point, points: [point], color: strokeColor.withAlphaComponent(0.36), width: width * 3)
        case .arrow:
            return AnnotationAction(kind: .arrow, start: point, end: point, color: strokeColor, width: width)
        case .rectangle:
            return AnnotationAction(kind: .rectangle, start: point, end: point, color: strokeColor, width: width)
        case .ellipse:
            return AnnotationAction(kind: .ellipse, start: point, end: point, color: strokeColor, width: width)
        case .blur:
            return AnnotationAction(kind: .blur, start: point, end: point, color: .clear, width: 0)
        case .pixelate:
            return AnnotationAction(kind: .pixelate, start: point, end: point, color: .clear, width: 0)
        case .select, .text, .eyedropper:
            return nil
        }
    }

    private func normalizedPoint(_ point: NSPoint, in rect: CGRect) -> NSPoint {
        NSPoint(x: min(max((point.x - rect.minX) / rect.width, 0), 1),
                y: min(max((point.y - rect.minY) / rect.height, 0), 1))
    }

    private func pointFromNormalized(_ point: NSPoint, in rect: CGRect) -> NSPoint {
        NSPoint(x: rect.minX + point.x * rect.width, y: rect.minY + point.y * rect.height)
    }

    private func clampedPoint(_ point: NSPoint) -> NSPoint {
        let rect = fittedImageRect
        return NSPoint(x: min(max(point.x, rect.minX), rect.maxX),
                       y: min(max(point.y, rect.minY), rect.maxY))
    }

    private func sampleColor(at point: NSPoint, image: CGImage) {
        let pixelX = min(image.width - 1, max(0, Int(point.x * CGFloat(image.width))))
        let pixelY = min(image.height - 1, max(0, Int(point.y * CGFloat(image.height))))
        var pixel = [UInt8](repeating: 0, count: 4)
        guard let context = CGContext(data: &pixel, width: 1, height: 1,
                                      bitsPerComponent: 8, bytesPerRow: 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        context.draw(image, in: CGRect(x: -pixelX, y: -pixelY, width: image.width, height: image.height))
        let color = NSColor(srgbRed: CGFloat(pixel[0]) / 255,
                            green: CGFloat(pixel[1]) / 255,
                            blue: CGFloat(pixel[2]) / 255,
                            alpha: 1)
        strokeColor = color
        NotificationCenter.default.post(name: .captureAnnotationColorDidChange, object: color)
    }

    private func beginInlineText(at point: NSPoint, normalized: NSPoint) {
        inlineTextField?.onCommit?(inlineTextField?.stringValue ?? "")
        let imageRect = fittedImageRect
        let fieldWidth = min(200, imageRect.width)
        let fieldX = min(max(point.x, imageRect.minX), imageRect.maxX - fieldWidth)
        let fieldY = min(max(point.y - 7, imageRect.minY), imageRect.maxY - 34)
        let field = InlineTextField(frame: NSRect(x: fieldX, y: fieldY, width: fieldWidth, height: 34))
        field.stringValue = ""
        field.placeholderString = "Type a label…"
        field.font = .boldSystemFont(ofSize: max(15, fittedImageRect.height * 0.035))
        field.textColor = strokeColor
        field.backgroundColor = NSColor.black.withAlphaComponent(0.78)
        field.drawsBackground = true
        field.isBordered = false
        field.focusRingType = .none
        field.wantsLayer = true
        field.layer?.cornerRadius = 7
        field.layer?.masksToBounds = true
        field.onCommit = { [weak self, weak field] text in
            guard let self else { field?.removeFromSuperview(); return }
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                field?.removeFromSuperview()
                self.inlineTextField = nil
                self.window?.makeFirstResponder(self)
                return
            }
            let width = self.strokeWidth / max(self.fittedImageRect.height, 1)
            self.actions.append(AnnotationAction(kind: .text, start: normalized, end: normalized, text: text, color: self.strokeColor, width: width))
            self.redoActions.removeAll()
            field?.removeFromSuperview()
            self.inlineTextField = nil
            self.invalidateRenderedImage()
            self.needsDisplay = true
            self.window?.makeFirstResponder(self)
        }
        field.onCancel = { [weak self, weak field] in
            field?.removeFromSuperview()
            self?.inlineTextField = nil
            self?.window?.makeFirstResponder(self)
        }
        inlineTextField = field
        addSubview(field)
        window?.makeFirstResponder(field)
        needsDisplay = true
    }

    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if modifiers.contains(.command), event.charactersIgnoringModifiers?.lowercased() == "z" {
            modifiers.contains(.shift) ? redo() : undo()
            return
        }
        if modifiers.contains(.command), event.charactersIgnoringModifiers?.lowercased() == "y" { redo(); return }
        guard !modifiers.contains(.command), !modifiers.contains(.control),
              let key = event.charactersIgnoringModifiers?.lowercased() else {
            super.keyDown(with: event)
            return
        }
        if let selected = AnnotationTool.allCases.first(where: { $0.key == key }) {
            tool = selected
        } else {
            super.keyDown(with: event)
        }
    }

    private func distance(_ a: NSPoint, _ b: NSPoint) -> CGFloat {
        hypot(a.x - b.x, a.y - b.y)
    }
}

private final class InlineTextField: NSTextField {
    var onCommit: ((String) -> Void)?
    var onCancel: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { onCancel?(); return }
        if event.keyCode == 36 || event.keyCode == 76 { onCommit?(stringValue); return }
        super.keyDown(with: event)
    }
}

enum AnnotationKind { case pen, highlighter, arrow, rectangle, ellipse, text, blur, pixelate, privacyRedaction }

struct AnnotationAction {
    var kind: AnnotationKind
    /// All geometry is normalized to the source image, with a bottom-left origin.
    var start: NSPoint
    var end: NSPoint
    var points: [NSPoint]
    var text: String?
    var color: NSColor
    /// Line width relative to source-image height.
    var width: CGFloat

    init(kind: AnnotationKind, start: NSPoint, end: NSPoint, points: [NSPoint] = [], text: String? = nil, color: NSColor, width: CGFloat) {
        self.kind = kind
        self.start = start
        self.end = end
        self.points = points
        self.text = text
        self.color = color
        self.width = width
    }

    func pixelRect(width imageWidth: Int, height imageHeight: Int) -> CGRect {
        let x1 = min(start.x, end.x) * CGFloat(imageWidth)
        let x2 = max(start.x, end.x) * CGFloat(imageWidth)
        let y1 = min(start.y, end.y) * CGFloat(imageHeight)
        let y2 = max(start.y, end.y) * CGFloat(imageHeight)
        return CGRect(x: x1, y: y1, width: max(1, x2 - x1), height: max(1, y2 - y1))
    }

    func draw(in context: CGContext, targetRect: CGRect) {
        let map: (NSPoint) -> CGPoint = { CGPoint(x: targetRect.minX + $0.x * targetRect.width,
                                                  y: targetRect.minY + $0.y * targetRect.height) }
        let lineWidth = max(0.7, width * targetRect.height)
        context.saveGState()
        context.setLineWidth(lineWidth)
        context.setLineCap(.round)
        context.setLineJoin(.round)

        switch kind {
        case .pen, .highlighter:
            guard points.count >= 2 else { break }
            context.setStrokeColor(color.cgColor)
            let mapped = points.map(map)
            context.beginPath()
            context.move(to: mapped[0])
            if mapped.count == 2 {
                context.addLine(to: mapped[1])
            } else {
                for index in 1..<mapped.count {
                    let current = mapped[index]
                    if index < mapped.count - 1 {
                        let next = mapped[index + 1]
                        let midpoint = CGPoint(x: (current.x + next.x) / 2, y: (current.y + next.y) / 2)
                        context.addQuadCurve(to: midpoint, control: current)
                    } else {
                        context.addLine(to: current)
                    }
                }
            }
            context.strokePath()
        case .arrow:
            context.setStrokeColor(color.cgColor)
            let a = map(start)
            let b = map(end)
            context.beginPath()
            context.move(to: a)
            context.addLine(to: b)
            context.strokePath()
            let angle = atan2(b.y - a.y, b.x - a.x)
            let head = lineWidth * 4
            for delta in [angle + .pi * 0.80, angle - .pi * 0.80] {
                context.move(to: b)
                context.addLine(to: CGPoint(x: b.x + cos(delta) * head, y: b.y + sin(delta) * head))
                context.strokePath()
            }
        case .rectangle:
            context.setStrokeColor(color.cgColor)
            let rect = rectFromPoints(map(start), map(end))
            let radius = min(5, min(rect.width / 5, rect.height / 5))
            context.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
            context.strokePath()
        case .ellipse:
            context.setStrokeColor(color.cgColor)
            context.strokeEllipse(in: rectFromPoints(map(start), map(end)))
        case .text:
            guard let text else { break }
            let font = CTFontCreateWithName("Helvetica-Bold" as CFString, max(12, targetRect.height * 0.035), nil)
            let attributes: [NSAttributedString.Key: Any] = [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): color.cgColor,
            ]
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
            context.textMatrix = .identity
            context.textPosition = map(start)
            CTLineDraw(line, context)
        case .blur, .pixelate:
            break // Rendered by CaptureRenderer before vector annotations.
        case .privacyRedaction:
            context.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
            context.fill(rectFromPoints(map(start), map(end)))
        }
        context.restoreGState()
    }

    private func rectFromPoints(_ a: CGPoint, _ b: CGPoint) -> CGRect {
        CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
    }
}

extension Notification.Name {
    static let captureAnnotationColorDidChange = Notification.Name("CaptureAnnotationColorDidChange")
}

final class PreviewController: NSObject, NSWindowDelegate {
    static let shared = PreviewController()

    private var window: NSWindow?
    private var annotationView: AnnotationView?
    private var infoLabel: NSTextField?
    private var copyButton: NSButton?
    private var revealButton: NSButton?
    private var colorWell: NSColorWell?
    private var backgroundSegment: NSSegmentedControl?
    private var toolButtons: [AnnotationTool: NSButton] = [:]
    private var privacyPassController: PrivacyPassWindowController?
    private var currentItem: CaptureItem?
    private var copyResetWorkItem: DispatchWorkItem?

    private override init() { super.init() }

    var isWindowVisible: Bool { window?.isVisible ?? false }

    func show(item: CaptureItem) {
        currentItem = item
        let window = makeWindowIfNeeded()
        refreshUI()
        AppActivation.activate()
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(annotationView)
    }

    func saveAs(for item: CaptureItem) {
        if currentItem?.id == item.id { currentItem = CaptureStore.shared.item(withID: item.id) ?? item }
        AppActivation.activate()
        beginSavePanel(for: item)
    }

    func revealInFinder(for item: CaptureItem) {
        if let url = item.savedURL, FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            saveAs(for: item)
        }
    }

    private func makeWindowIfNeeded() -> NSWindow {
        if let window { return window }

        let contentRect = NSRect(x: 0, y: 0, width: 1120, height: 760)
        let newWindow = NSWindow(contentRect: contentRect,
                                 styleMask: [.titled, .closable, .miniaturizable, .resizable],
                                 backing: .buffered, defer: false)
        newWindow.title = "Capture Studio"
        newWindow.isReleasedWhenClosed = false
        newWindow.minSize = NSSize(width: 760, height: 540)
        newWindow.tabbingMode = .disallowed
        newWindow.delegate = self

        let root = NSVisualEffectView(frame: contentRect)
        root.material = .hudWindow
        root.blendingMode = .behindWindow
        root.state = .active
        root.appearance = NSAppearance(named: .darkAqua)
        root.wantsLayer = true
        newWindow.contentView = root

        let title = NSTextField(labelWithString: "Capture Studio")
        title.font = NSFont.systemFont(ofSize: 17, weight: .semibold)
        title.textColor = .white
        let infoLabel = NSTextField(labelWithString: "")
        infoLabel.font = NSFont.systemFont(ofSize: 11, weight: .medium)
        infoLabel.textColor = NSColor.white.withAlphaComponent(0.6)
        infoLabel.lineBreakMode = .byTruncatingMiddle
        let titleStack = NSStackView(views: [title, infoLabel])
        titleStack.orientation = .vertical
        titleStack.alignment = .leading
        titleStack.spacing = 2

        let backgrounds = NSSegmentedControl(labels: StudioBackground.allCases.map(\.title),
                                              trackingMode: .selectOne,
                                              target: self, action: #selector(backgroundChanged(_:)))
        backgrounds.segmentStyle = .rounded
        backgrounds.selectedSegment = StudioBackground.studio.rawValue
        backgrounds.controlSize = .small

        let privacyButton = makeActionButton(title: "Privacy", symbol: "checkmark.shield", action: #selector(privacyPassAction))
        privacyButton.toolTip = "Scan locally for sensitive text and make a reviewed safe copy"
        let copyButton = makeActionButton(title: "Copy", symbol: "doc.on.doc", action: #selector(copyAgain))
        let saveButton = makeActionButton(title: "Save…", symbol: "square.and.arrow.down", action: #selector(saveAsAction))
        let revealButton = makeActionButton(title: "Reveal", symbol: "folder", action: #selector(revealAction))
        self.copyButton = copyButton
        self.revealButton = revealButton

        let headerSpacer = NSView()
        headerSpacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let header = NSStackView(views: [titleStack, headerSpacer, backgrounds, privacyButton, copyButton, saveButton, revealButton])
        header.translatesAutoresizingMaskIntoConstraints = false
        header.orientation = .horizontal
        header.alignment = .centerY
        header.spacing = 9
        root.addSubview(header)

        let canvas = AnnotationView(frame: .zero)
        canvas.translatesAutoresizingMaskIntoConstraints = false
        canvas.wantsLayer = true
        canvas.backgroundStyle = .studio
        canvas.onToolChanged = { [weak self] selected in self?.updateSelectedTool(selected) }
        root.addSubview(canvas)

        let toolbar = makeToolbar()
        toolbar.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(toolbar)

        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: root.topAnchor, constant: 12),
            header.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            header.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
            header.heightAnchor.constraint(equalToConstant: 48),

            canvas.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 6),
            canvas.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            canvas.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            canvas.bottomAnchor.constraint(equalTo: root.bottomAnchor),

            toolbar.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            toolbar.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -16),
            toolbar.heightAnchor.constraint(equalToConstant: 48),
        ])

        NotificationCenter.default.addObserver(self, selector: #selector(annotationColorChanged(_:)), name: .captureAnnotationColorDidChange, object: nil)
        self.window = newWindow
        self.annotationView = canvas
        self.infoLabel = infoLabel
        self.backgroundSegment = backgrounds
        newWindow.center()
        return newWindow
    }

    private func makeToolbar() -> NSVisualEffectView {
        let effect = NSVisualEffectView()
        effect.material = .hudWindow
        effect.blendingMode = .withinWindow
        effect.state = .active
        effect.appearance = NSAppearance(named: .darkAqua)
        effect.wantsLayer = true
        effect.layer?.cornerRadius = 15
        effect.layer?.masksToBounds = true
        effect.layer?.borderWidth = 1
        effect.layer?.borderColor = NSColor.white.withAlphaComponent(0.14).cgColor

        let row = NSStackView()
        row.translatesAutoresizingMaskIntoConstraints = false
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 3
        effect.addSubview(row)

        for tool in AnnotationTool.allCases {
            let button = NSButton(image: NSImage(systemSymbolName: tool.symbol, accessibilityDescription: tool.title) ?? NSImage(),
                                  target: self, action: #selector(toolButtonClicked(_:)))
            button.tag = AnnotationTool.allCases.firstIndex(of: tool) ?? 0
            button.toolTip = "\(tool.title) (\(tool.key.uppercased()))"
            button.setAccessibilityLabel(tool.title)
            button.bezelStyle = .regularSquare
            button.isBordered = false
            button.imagePosition = .imageOnly
            button.contentTintColor = NSColor.white.withAlphaComponent(0.84)
            button.wantsLayer = true
            button.layer?.cornerRadius = 8
            button.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                button.widthAnchor.constraint(equalToConstant: 34),
                button.heightAnchor.constraint(equalToConstant: 34),
            ])
            toolButtons[tool] = button
            row.addArrangedSubview(button)
        }

        row.setCustomSpacing(10, after: toolButtons[.eyedropper]!)
        let colorWell = NSColorWell(style: .minimal)
        colorWell.color = .systemRed
        colorWell.target = self
        colorWell.action = #selector(colorChanged(_:))
        colorWell.toolTip = "Annotation color"
        colorWell.setAccessibilityLabel("Annotation color")
        colorWell.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([colorWell.widthAnchor.constraint(equalToConstant: 34), colorWell.heightAnchor.constraint(equalToConstant: 34)])
        row.addArrangedSubview(colorWell)
        self.colorWell = colorWell

        let widthSlider = NSSlider(value: 3, minValue: 1, maxValue: 10, target: self, action: #selector(strokeWidthChanged(_:)))
        widthSlider.controlSize = .small
        widthSlider.isContinuous = true
        widthSlider.toolTip = "Stroke width"
        widthSlider.translatesAutoresizingMaskIntoConstraints = false
        widthSlider.widthAnchor.constraint(equalToConstant: 76).isActive = true
        row.addArrangedSubview(widthSlider)

        let divider = NSBox()
        divider.boxType = .separator
        divider.translatesAutoresizingMaskIntoConstraints = false
        divider.widthAnchor.constraint(equalToConstant: 1).isActive = true
        divider.heightAnchor.constraint(equalToConstant: 22).isActive = true
        row.addArrangedSubview(divider)

        row.addArrangedSubview(makeIconButton("Undo", symbol: "arrow.uturn.backward", action: #selector(undoAnnotation)))
        row.addArrangedSubview(makeIconButton("Redo", symbol: "arrow.uturn.forward", action: #selector(redoAnnotation)))
        row.addArrangedSubview(makeIconButton("Clear annotations", symbol: "trash", action: #selector(clearAnnotations)))

        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: effect.leadingAnchor, constant: 9),
            row.trailingAnchor.constraint(equalTo: effect.trailingAnchor, constant: -9),
            row.topAnchor.constraint(equalTo: effect.topAnchor, constant: 7),
            row.bottomAnchor.constraint(equalTo: effect.bottomAnchor, constant: -7),
        ])
        updateSelectedTool(.select)
        return effect
    }

    private func makeIconButton(_ title: String, symbol: String, action: Selector) -> NSButton {
        let button = NSButton(image: NSImage(systemSymbolName: symbol, accessibilityDescription: title) ?? NSImage(), target: self, action: action)
        button.toolTip = title
        button.setAccessibilityLabel(title)
        button.bezelStyle = .regularSquare
        button.isBordered = false
        button.imagePosition = .imageOnly
        button.contentTintColor = NSColor.white.withAlphaComponent(0.84)
        button.wantsLayer = true
        button.layer?.cornerRadius = 8
        button.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([button.widthAnchor.constraint(equalToConstant: 32), button.heightAnchor.constraint(equalToConstant: 34)])
        return button
    }

    private func makeActionButton(title: String, symbol: String, action: Selector) -> NSButton {
        let button = NSButton(title: title, target: self, action: action)
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
        button.imagePosition = .imageLeading
        button.bezelStyle = .rounded
        button.controlSize = .small
        button.toolTip = title
        return button
    }

    private func refreshUI() {
        guard let item = currentItem, let cgImage = ImageUtils.cgImage(from: item.pngData) else { return }
        annotationView?.baseImage = cgImage
        annotationView?.clearAnnotations()
        annotationView?.backgroundStyle = .studio
        backgroundSegment?.selectedSegment = StudioBackground.studio.rawValue
        annotationView?.tool = .select
        updateInfo()
        copyButton?.isEnabled = true
    }

    private func updateInfo() {
        guard let item = currentItem, let infoLabel else { return }
        let time = CaptureNaming.timeFormatter.string(from: item.createdAt)
        infoLabel.stringValue = "\(item.pixelWidth) × \(item.pixelHeight) px   ·   \(time)"
        if let url = item.savedURL, FileManager.default.fileExists(atPath: url.path) {
            infoLabel.toolTip = "Saved to \(Preferences.abbreviatedPath(url))"
            revealButton?.isEnabled = true
        } else {
            infoLabel.toolTip = "In memory only — save a copy when you’re ready"
            revealButton?.isEnabled = false
        }
    }

    private func itemForCurrentSelection() -> CaptureItem? {
        guard let currentItem else { return nil }
        return CaptureStore.shared.item(withID: currentItem.id) ?? currentItem
    }

    private func updateSelectedTool(_ selected: AnnotationTool) {
        for (tool, button) in toolButtons {
            let isSelected = tool == selected
            button.layer?.backgroundColor = isSelected ? NSColor.controlAccentColor.withAlphaComponent(0.85).cgColor : NSColor.clear.cgColor
            button.contentTintColor = isSelected ? .white : NSColor.white.withAlphaComponent(0.78)
        }
    }

    @objc private func toolButtonClicked(_ sender: NSButton) {
        guard AnnotationTool.allCases.indices.contains(sender.tag) else { return }
        annotationView?.commitInlineText()
        annotationView?.tool = AnnotationTool.allCases[sender.tag]
        window?.makeFirstResponder(annotationView)
    }

    @objc private func colorChanged(_ sender: NSColorWell) { annotationView?.strokeColor = sender.color }
    @objc private func strokeWidthChanged(_ sender: NSSlider) { annotationView?.strokeWidth = CGFloat(sender.doubleValue) }

    @objc private func annotationColorChanged(_ notification: Notification) {
        guard let color = notification.object as? NSColor else { return }
        colorWell?.color = color
        annotationView?.strokeColor = color
    }

    @objc private func backgroundChanged(_ sender: NSSegmentedControl) {
        guard let style = StudioBackground(rawValue: sender.selectedSegment) else { return }
        annotationView?.backgroundStyle = style
    }

    @objc private func undoAnnotation() { annotationView?.undo(); window?.makeFirstResponder(annotationView) }
    @objc private func redoAnnotation() { annotationView?.redo(); window?.makeFirstResponder(annotationView) }
    @objc private func clearAnnotations() { annotationView?.clearAnnotations(); window?.makeFirstResponder(annotationView) }

    @objc private func privacyPassAction() {
        guard let annotationView else { return }
        if privacyPassController == nil { privacyPassController = PrivacyPassWindowController() }
        privacyPassController?.show(annotationView: annotationView) { [weak self] in
            guard let data = self?.annotationView?.renderedData() else { return false }
            return Clipboard.copy(pngData: data)
        }
    }

    @objc private func copyAgain() {
        guard let item = itemForCurrentSelection() else { return }
        let data = annotationView?.renderedData() ?? item.pngData
        if Clipboard.copy(pngData: data) {
            copyButton?.title = "Copied ✓"
            copyResetWorkItem?.cancel()
            let work = DispatchWorkItem { [weak self] in self?.copyButton?.title = "Copy" }
            copyResetWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.4, execute: work)
        } else {
            presentError("Could not copy the capture to the clipboard.")
        }
    }

    @objc private func saveAsAction() {
        guard let item = itemForCurrentSelection() else { return }
        beginSavePanel(for: item, annotated: true)
    }

    @objc private func revealAction() {
        guard let item = itemForCurrentSelection(), let url = item.savedURL,
              FileManager.default.fileExists(atPath: url.path) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    private func beginSavePanel(for item: CaptureItem, annotated: Bool = false) {
        let panel = NSSavePanel()
        panel.title = "Save Capture"
        panel.prompt = "Save"
        panel.nameFieldStringValue = item.savedURL?.lastPathComponent ?? CaptureNaming.fileName(for: item.createdAt)
        panel.allowedContentTypes = [.png]
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false

        let preferredDirectory = item.savedURL?.deletingLastPathComponent() ?? Preferences.saveDirectoryURL
        if FileManager.default.fileExists(atPath: preferredDirectory.path) {
            panel.directoryURL = preferredDirectory
        } else if let pictures = FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask).first {
            panel.directoryURL = pictures
        }

        AppActivation.activate()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let data = (annotated ? annotationView?.renderedData() : nil) ?? item.pngData
        do {
            try data.write(to: url, options: .atomic)
        } catch {
            presentError("Could not save the capture.", informative: "\(url.path)\n\n\(error.localizedDescription)")
            return
        }

        CaptureStore.shared.markSaved(id: item.id, url: url)
        if currentItem?.id == item.id {
            currentItem = item.withSavedURL(url)
            updateInfo()
        }
    }

    func presentError(_ message: String, informative: String? = nil) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = message
        if let informative { alert.informativeText = informative }
        alert.addButton(withTitle: "OK")
        AppActivation.activate()
        alert.runModal()
    }

    func windowWillClose(_ notification: Notification) {
        copyResetWorkItem?.cancel()
        copyResetWorkItem = nil
    }
}

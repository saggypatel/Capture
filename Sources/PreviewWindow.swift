import AppKit
import UniformTypeIdentifiers

/// Lightweight preview and annotation editor for a recent capture.
enum AnnotationTool: String, CaseIterable {
    case select, pen, highlighter, arrow, rectangle, ellipse, text, blur, eyedropper
}

final class AnnotationView: NSView {
    var baseImage: CGImage?
    var tool: AnnotationTool = .select
    var strokeColor: NSColor = .systemRed
    var strokeWidth: CGFloat = 3

    private var dragStart = NSPoint.zero
    private var dragPoint = NSPoint.zero
    private var isDragging = false
    private var actions: [AnnotationAction] = []
    private var inProgress: AnnotationAction?

    override var isFlipped: Bool { false }

    private var fittedImageRect: CGRect {
        guard let image = baseImage, bounds.width > 0, bounds.height > 0 else { return bounds }
        let imageSize = CGSize(width: image.width, height: image.height)
        let scale = min(bounds.width / imageSize.width, bounds.height / imageSize.height)
        let size = CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
        return CGRect(x: (bounds.width - size.width) / 2,
                      y: (bounds.height - size.height) / 2,
                      width: size.width,
                      height: size.height)
    }

    private func pointInsideFittedImage(_ point: NSPoint) -> Bool {
        fittedImageRect.contains(point)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let image = baseImage else { return }
        guard let context = NSGraphicsContext.current?.cgContext else { return }

        // Fit the image into the view while preserving aspect ratio. Store the fitted
        // rectangle so mouse coordinates, annotations, and export use the same mapping.
        let fitted = fittedImageRect
        context.saveGState()
        context.interpolationQuality = .high
        context.draw(image, in: fitted)
        context.restoreGState()

        for action in actions + (inProgress.map { [$0] } ?? []) {
            action.draw(in: context, imagePixelSize: CGSize(width: image.width, height: image.height), viewSize: bounds.size)
        }
    }

    func undo() {
        _ = actions.popLast()
        needsDisplay = true
    }

    func clearAnnotations() {
        actions.removeAll()
        inProgress = nil
        needsDisplay = true
    }

    func renderedData() -> Data? {
        guard let image = baseImage else { return nil }
        let width = image.width
        let height = image.height
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        guard let context = CGContext(data: nil, width: width, height: height,
                                      bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: colorSpace, bitmapInfo: bitmapInfo) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))

        let viewRect = fittedImageRect
        for action in actions {
            action.draw(in: context, imagePixelSize: CGSize(width: width, height: height), viewSize: viewRect.size, viewOrigin: viewRect.origin, renderingPixels: true)
        }

        guard let result = context.makeImage() else { return nil }
        return ImageUtils.pngData(from: result)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        let rawPoint = convert(event.locationInWindow, from: nil)
        guard pointInsideFittedImage(rawPoint) else { return }
        let point = clampedPoint(rawPoint)
        dragStart = point
        dragPoint = point

        if tool == .eyedropper {
            sampleColor(at: point)
            tool = .select
            return
        }

        if tool == .text {
            requestText(at: point)
            return
        }

        isDragging = true
        inProgress = action(for: point)
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard isDragging else { return }
        dragPoint = clampedPoint(convert(event.locationInWindow, from: nil))
        updateInProgress()
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard isDragging, var action = inProgress else { return }
        dragPoint = clampedPoint(convert(event.locationInWindow, from: nil))
        action.end = dragPoint
        if action.points.count >= 2 || abs(action.end.x - action.start.x) >= 2 || abs(action.end.y - action.start.y) >= 2 {
            actions.append(action)
        }
        inProgress = nil
        isDragging = false
        needsDisplay = true
    }

    private func action(for point: NSPoint) -> AnnotationAction? {
        switch tool {
        case .pen:
            return AnnotationAction(kind: .pen, start: point, end: point, points: [point], color: strokeColor, width: strokeWidth)
        case .highlighter:
            return AnnotationAction(kind: .highlighter, start: point, end: point, points: [point], color: strokeColor.withAlphaComponent(0.35), width: strokeWidth * 3)
        case .arrow:
            return AnnotationAction(kind: .arrow, start: point, end: point, points: [], color: strokeColor, width: strokeWidth)
        case .rectangle:
            return AnnotationAction(kind: .rectangle, start: point, end: point, points: [], color: strokeColor, width: strokeWidth)
        case .ellipse:
            return AnnotationAction(kind: .ellipse, start: point, end: point, points: [], color: strokeColor, width: strokeWidth)
        case .blur:
            return AnnotationAction(kind: .blur, start: point, end: point, points: [], color: .clear, width: strokeWidth * 4)
        default:
            return nil
        }
    }

    private func updateInProgress() {
        guard var action = inProgress else { return }
        action.end = dragPoint
        if action.kind == .pen || action.kind == .highlighter {
            action.points.append(dragPoint)
        }
        inProgress = action
    }

    private func clampedPoint(_ point: NSPoint) -> NSPoint {
        let rect = fittedImageRect
        return NSPoint(x: min(max(point.x, rect.minX), rect.maxX),
                       y: min(max(point.y, rect.minY), rect.maxY))
    }

    private func sampleColor(at point: NSPoint) {
        guard let image = baseImage else { return }
        let rect = fittedImageRect
        let pixelX = Int(((point.x - rect.minX) / rect.width * CGFloat(image.width)).rounded(.down))
        let pixelY = Int(((point.y - rect.minY) / rect.height * CGFloat(image.height)).rounded(.down))
        guard pixelX >= 0, pixelX < image.width, pixelY >= 0, pixelY < image.height else { return }

        let space = CGColorSpaceCreateDeviceRGB()
        var pixel = [UInt8](repeating: 0, count: 4)
        guard let context = CGContext(data: &pixel, width: 1, height: 1,
                                      bitsPerComponent: 8, bytesPerRow: 4,
                                      space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        context.draw(image, in: CGRect(x: -CGFloat(pixelX), y: -CGFloat(pixelY), width: CGFloat(image.width), height: CGFloat(image.height)))
        let color = NSColor(srgbRed: CGFloat(pixel[0]) / 255,
                            green: CGFloat(pixel[1]) / 255,
                            blue: CGFloat(pixel[2]) / 255,
                            alpha: 1)
        strokeColor = color
        NotificationCenter.default.post(name: .captureAnnotationColorDidChange, object: color)
    }

    private func requestText(at point: NSPoint) {
        let alert = NSAlert()
        alert.messageText = "Add text"
        alert.addButton(withTitle: "Add")
        alert.addButton(withTitle: "Cancel")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        if alert.runModal() == .alertFirstButtonReturn, !field.stringValue.isEmpty {
            actions.append(AnnotationAction(kind: .text, start: point, end: point, points: [], text: field.stringValue, color: strokeColor, width: strokeWidth))
            needsDisplay = true
        }
    }
}

enum AnnotationKind { case pen, highlighter, arrow, rectangle, ellipse, text, blur }

struct AnnotationAction {
    var kind: AnnotationKind
    var start: NSPoint
    var end: NSPoint
    var points: [NSPoint]
    var text: String?
    var color: NSColor
    var width: CGFloat

    init(kind: AnnotationKind, start: NSPoint, end: NSPoint, points: [NSPoint] = [], text: String? = nil, color: NSColor, width: CGFloat) {
        self.kind = kind; self.start = start; self.end = end; self.points = points
        self.text = text; self.color = color; self.width = width
    }

    func draw(in context: CGContext, imagePixelSize: CGSize, viewSize: CGSize, viewOrigin: NSPoint = .zero, renderingPixels: Bool = false) {
        let scaleX = renderingPixels ? imagePixelSize.width / viewSize.width : 1
        let scaleY = renderingPixels ? imagePixelSize.height / viewSize.height : 1
        let convertPoint: (NSPoint) -> CGPoint = { point in
            let px = point.x - viewOrigin.x
            let py = point.y - viewOrigin.y
            if renderingPixels {
                return CGPoint(x: px * scaleX, y: py * scaleY)
            }
            return CGPoint(x: px, y: py)
        }

        context.saveGState()
        context.setLineWidth(width * (renderingPixels ? min(scaleX, scaleY) : 1))
        context.setLineCap(.round)
        context.setLineJoin(.round)

        switch kind {
        case .pen, .highlighter:
            guard points.count >= 2 else { break }
            context.setStrokeColor(color.cgColor)
            context.beginPath()
            context.move(to: convertPoint(points[0]))
            for point in points.dropFirst() { context.addLine(to: convertPoint(point)) }
            context.strokePath()
        case .arrow:
            context.setStrokeColor(color.cgColor)
            let a = convertPoint(start); let b = convertPoint(end)
            context.beginPath(); context.move(to: a); context.addLine(to: b); context.strokePath()
            let angle = atan2(b.y - a.y, b.x - a.x)
            let head = width * (renderingPixels ? min(scaleX, scaleY) : 1) * 4
            for delta in [angle + .pi * 0.80, angle - .pi * 0.80] {
                context.move(to: b)
                context.addLine(to: CGPoint(x: b.x + cos(delta) * head, y: b.y + sin(delta) * head))
                context.strokePath()
            }
        case .rectangle:
            context.setStrokeColor(color.cgColor)
            let rect = rectFromPoints(convertPoint(start), convertPoint(end))
            context.stroke(rect)
        case .ellipse:
            context.setStrokeColor(color.cgColor)
            context.strokeEllipse(in: rectFromPoints(convertPoint(start), convertPoint(end)))
        case .text:
            if let text {
                let fontSize = 18 * (renderingPixels ? min(scaleX, scaleY) : 1)
                let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.boldSystemFont(ofSize: fontSize), .foregroundColor: color]
                let point = convertPoint(start)
                context.saveGState()
                context.textMatrix = .identity
                context.translateBy(x: 0, y: point.y)
                context.scaleBy(x: 1, y: -1)
                (text as NSString).draw(at: NSPoint(x: point.x, y: -fontSize), withAttributes: attrs)
                context.restoreGState()
            }
        case .blur:
            let rect = rectFromPoints(convertPoint(start), convertPoint(end))
            context.saveGState()
            context.clip(to: rect)
            context.setFillColor(NSColor(white: 0.55, alpha: 1).cgColor)
            context.fill(rect)
            context.restoreGState()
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
    private var imageView: NSImageView?
    private var toolBar: NSStackView?
    private var infoLabel: NSTextField?
    private var copyButton: NSButton?
    private var saveButton: NSButton?
    private var revealButton: NSButton?
    private var undoButton: NSButton?
    private var colorWell: NSColorWell?
    private var backgroundSegment: NSSegmentedControl?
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
    }

    func saveAs(for item: CaptureItem) {
        if currentItem?.id == item.id { currentItem = CaptureStore.shared.item(withID: item.id) ?? item }
        AppActivation.activate()
        beginSavePanel(for: item)
    }

    func revealInFinder(for item: CaptureItem) {
        if let url = item.savedURL, FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else { saveAs(for: item) }
    }

    private func makeWindowIfNeeded() -> NSWindow {
        if let window { return window }

        let contentRect = NSRect(x: 0, y: 0, width: 980, height: 650)
        let newWindow = NSWindow(contentRect: contentRect, styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        newWindow.title = "Capture Preview"
        newWindow.isReleasedWhenClosed = false
        newWindow.minSize = NSSize(width: 720, height: 480)
        newWindow.tabbingMode = .disallowed
        newWindow.delegate = self

        let root = NSView(frame: contentRect)
        root.autoresizingMask = [.width, .height]
        newWindow.contentView = root

        let toolNames = ["Select", "Pen", "Highlight", "Arrow", "Box", "Ellipse", "Text", "Blur", "Color"]
        let toolSegment = NSSegmentedControl(labels: toolNames, trackingMode: .selectOne, target: self, action: #selector(toolChanged(_:)))
        toolSegment.segmentStyle = .rounded
        toolSegment.translatesAutoresizingMaskIntoConstraints = false
        toolSegment.selectedSegment = 0

        let colorWell = NSColorWell(style: .minimal)
        colorWell.translatesAutoresizingMaskIntoConstraints = false
        colorWell.color = .systemRed
        colorWell.target = self
        colorWell.action = #selector(colorChanged(_:))

        let undoButton = NSButton(title: "Undo", target: self, action: #selector(undoAnnotation))
        undoButton.bezelStyle = .rounded

        let clearButton = NSButton(title: "Clear", target: self, action: #selector(clearAnnotations))
        clearButton.bezelStyle = .rounded

        let backgrounds = NSSegmentedControl(labels: ["Original", "White", "Black", "Gradient"], trackingMode: .selectOne, target: self, action: #selector(backgroundChanged(_:)))
        backgrounds.translatesAutoresizingMaskIntoConstraints = false
        backgrounds.segmentStyle = .rounded
        backgrounds.selectedSegment = 0

        let toolbar = NSStackView(views: [toolSegment, colorWell, undoButton, clearButton, backgrounds])
        toolbar.translatesAutoresizingMaskIntoConstraints = false
        toolbar.orientation = .horizontal
        toolbar.spacing = 10
        toolbar.alignment = .centerY
        root.addSubview(toolbar)

        let canvas = AnnotationView(frame: NSRect(x: 16, y: 62, width: contentRect.width - 32, height: contentRect.height - 112))
        canvas.translatesAutoresizingMaskIntoConstraints = false
        canvas.wantsLayer = true
        canvas.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        root.addSubview(canvas)

        let infoLabel = NSTextField(labelWithString: "")
        infoLabel.font = NSFont.systemFont(ofSize: 12)
        infoLabel.textColor = .secondaryLabelColor
        infoLabel.lineBreakMode = .byTruncatingMiddle

        let copyButton = NSButton(title: "Copy Again", target: self, action: #selector(copyAgain))
        copyButton.bezelStyle = .rounded
        copyButton.keyEquivalent = "c"
        let saveButton = NSButton(title: "Save As…", target: self, action: #selector(saveAsAction))
        saveButton.bezelStyle = .rounded
        saveButton.keyEquivalent = "s"
        let revealButton = NSButton(title: "Reveal in Finder", target: self, action: #selector(revealAction))
        revealButton.bezelStyle = .rounded

        let buttons = NSStackView(views: [revealButton, saveButton, copyButton])
        buttons.orientation = .horizontal
        buttons.spacing = 8

        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let bottomBar = NSStackView(views: [infoLabel, spacer, buttons])
        bottomBar.translatesAutoresizingMaskIntoConstraints = false
        bottomBar.orientation = .horizontal
        bottomBar.alignment = .centerY
        root.addSubview(bottomBar)

        NSLayoutConstraint.activate([
            toolbar.topAnchor.constraint(equalTo: root.topAnchor, constant: 12),
            toolbar.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            toolbar.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -16),

            canvas.topAnchor.constraint(equalTo: toolbar.bottomAnchor, constant: 10),
            canvas.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            canvas.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            canvas.bottomAnchor.constraint(equalTo: bottomBar.topAnchor, constant: -10),

            bottomBar.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 18),
            bottomBar.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -18),
            bottomBar.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -14),
        ])

        NotificationCenter.default.addObserver(self, selector: #selector(annotationColorChanged(_:)), name: .captureAnnotationColorDidChange, object: nil)

        self.window = newWindow
        self.annotationView = canvas
        self.toolBar = toolbar
        self.infoLabel = infoLabel
        self.copyButton = copyButton
        self.saveButton = saveButton
        self.revealButton = revealButton
        self.undoButton = undoButton
        self.colorWell = colorWell
        self.backgroundSegment = backgrounds
        newWindow.center()
        return newWindow
    }

    private func refreshUI() {
        guard let item = currentItem else { return }
        guard let cgImage = ImageUtils.cgImage(from: item.pngData) else { return }
        annotationView?.baseImage = cgImage
        annotationView?.clearAnnotations()
        annotationView?.needsDisplay = true
        updateInfo()
        copyButton?.isEnabled = true
        saveButton?.isEnabled = true
    }

    private func updateInfo() {
        guard let item = currentItem, let infoLabel else { return }
        let time = CaptureNaming.timeFormatter.string(from: item.createdAt)
        let dimensions = "\(item.pixelWidth) × \(item.pixelHeight) px"
        if let url = item.savedURL, FileManager.default.fileExists(atPath: url.path) {
            infoLabel.stringValue = "\(dimensions)  •  \(time)  •  Saved to \(Preferences.abbreviatedPath(url))"
            revealButton?.isEnabled = true
        } else {
            infoLabel.stringValue = "\(dimensions)  •  \(time)  •  Not saved"
            revealButton?.isEnabled = false
        }
    }

    private func itemForCurrentSelection() -> CaptureItem? {
        guard let currentItem else { return nil }
        return CaptureStore.shared.item(withID: currentItem.id) ?? currentItem
    }

    @objc private func toolChanged(_ sender: NSSegmentedControl) {
        let tools: [AnnotationTool] = [.select, .pen, .highlighter, .arrow, .rectangle, .ellipse, .text, .blur, .eyedropper]
        annotationView?.tool = tools[sender.selectedSegment]
    }

    @objc private func colorChanged(_ sender: NSColorWell) {
        annotationView?.strokeColor = sender.color
    }

    @objc private func annotationColorChanged(_ notification: Notification) {
        if let color = notification.object as? NSColor { colorWell?.color = color; annotationView?.strokeColor = color }
    }

    @objc private func undoAnnotation() { annotationView?.undo() }

    @objc private func clearAnnotations() { annotationView?.clearAnnotations() }

    @objc private func backgroundChanged(_ sender: NSSegmentedControl) {
        switch sender.selectedSegment {
        case 1: annotationView?.layer?.backgroundColor = NSColor.white.cgColor
        case 2: annotationView?.layer?.backgroundColor = NSColor.black.cgColor
        case 3:
            let gradient = CAGradientLayer()
            gradient.colors = [NSColor.systemBlue.cgColor, NSColor.systemPurple.cgColor]
            gradient.startPoint = CGPoint(x: 0, y: 0); gradient.endPoint = CGPoint(x: 1, y: 1)
            gradient.frame = annotationView?.bounds ?? .zero
            annotationView?.layer?.sublayers = [gradient]
        default:
            annotationView?.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
            annotationView?.layer?.sublayers = nil
        }
        annotationView?.needsDisplay = true
    }

    @objc private func copyAgain() {
        guard let item = itemForCurrentSelection() else { return }
        let data = annotationView?.renderedData() ?? item.pngData
        if Clipboard.copy(pngData: data) {
            copyButton?.title = "Copied ✓"
            copyResetWorkItem?.cancel()
            let work = DispatchWorkItem { [weak self] in self?.copyButton?.title = "Copy Again" }
            copyResetWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.4, execute: work)
        } else { presentError("Could not copy the capture to the clipboard.") }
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
        let response = panel.runModal()
        guard response == .OK, let url = panel.url else { return }

        let data = (annotated ? annotationView?.renderedData() : nil) ?? item.pngData
        do { try data.write(to: url, options: .atomic) }
        catch {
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

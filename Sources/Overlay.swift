import AppKit

/// Presents one frozen-image overlay per display and reports the selection as a rectangle
/// in that display's view points (origin bottom-left).
final class OverlayController {
    private var windows: [OverlayWindow] = []
    private var keyMonitor: Any?
    private var isActive = false
    private var finishHandler: ((DisplaySnapshot, CGRect) -> Void)?
    private var cancelHandler: (() -> Void)?

    func start(
        snapshots: [DisplaySnapshot],
        onFinish: @escaping (DisplaySnapshot, CGRect) -> Void,
        onCancel: @escaping () -> Void
    ) {
        guard !isActive, !snapshots.isEmpty else { return }
        isActive = true
        finishHandler = onFinish
        cancelHandler = onCancel

        AppActivation.activate()

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 {
                self?.cancel()
                return nil
            }
            return event
        }

        for snapshot in snapshots {
            makeOverlay(for: snapshot)
        }

        for window in windows {
            window.orderFrontRegardless()
        }
        if let first = windows.first {
            first.makeKey()
        }
    }

    private func makeOverlay(for snapshot: DisplaySnapshot) {
        let screenFrame = snapshot.screen.frame
        let window = OverlayWindow(
            contentRect: screenFrame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false,
            screen: snapshot.screen
        )
        window.setFrame(screenFrame, display: false)
        window.level = .screenSaver
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = false
        window.acceptsMouseMovedEvents = true
        window.isMovable = false
        window.isMovableByWindowBackground = false
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none

        let view = SelectionView(frame: NSRect(origin: .zero, size: screenFrame.size), snapshot: snapshot)
        view.autoresizingMask = [.width, .height]
        view.onFinish = { [weak self] selection in
            self?.finish(snapshot: snapshot, selection: selection)
        }
        view.onCancel = { [weak self] in
            self?.cancel()
        }

        window.contentView = view
        windows.append(window)
    }

    private func finish(snapshot: DisplaySnapshot, selection: CGRect) {
        guard isActive else { return }
        let handler = finishHandler
        closeAll()
        // Let the mouse-up event unwind and the overlays disappear before cropping.
        DispatchQueue.main.async {
            handler?(snapshot, selection)
        }
    }

    private func cancel() {
        guard isActive else { return }
        let handler = cancelHandler
        closeAll()
        DispatchQueue.main.async {
            handler?()
        }
    }

    private func closeAll() {
        isActive = false
        finishHandler = nil
        cancelHandler = nil

        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }

        for window in windows {
            window.orderOut(nil)
            window.close()
        }
        windows.removeAll()
        NSCursor.arrow.set()
    }
}

private final class OverlayWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

private final class SelectionView: NSView {
    let snapshot: DisplaySnapshot
    var onFinish: ((CGRect) -> Void)?
    var onCancel: (() -> Void)?

    private var startPoint: NSPoint = .zero
    private var currentPoint: NSPoint = .zero
    private var isDragging = false
    private var selection: CGRect = .zero

    init(frame: NSRect, snapshot: DisplaySnapshot) {
        self.snapshot = snapshot
        super.init(frame: frame)
        wantsLayer = false
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var acceptsFirstResponder: Bool { true }
    override var isOpaque: Bool { false }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .crosshair)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.invalidateCursorRects(for: self)
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }

        let hasSelection = selection.width > 0.5 && selection.height > 0.5

        // Dim everything outside the selection with an even-odd cut-out.
        context.saveGState()
        context.setFillColor(NSColor.black.withAlphaComponent(0.42).cgColor)
        if hasSelection {
            context.addRect(bounds)
            context.addRect(selection)
            context.fillPath(using: .evenOdd)
        } else {
            context.fill(bounds)
        }
        context.restoreGState()

        if isDragging, hasSelection {
            drawGuideLines(in: context)
            drawSelectionBorder()
            drawBadge()
        }

        if !isDragging, !hasSelection {
            drawHint()
        }
    }

    private func drawGuideLines(in context: CGContext) {
        context.saveGState()
        context.setStrokeColor(NSColor.white.withAlphaComponent(0.32).cgColor)
        context.setLineWidth(1)
        context.setLineDash(phase: 0, lengths: [4, 4])
        for x in [selection.minX, selection.maxX] {
            context.move(to: CGPoint(x: x, y: 0))
            context.addLine(to: CGPoint(x: x, y: bounds.height))
        }
        for y in [selection.minY, selection.maxY] {
            context.move(to: CGPoint(x: 0, y: y))
            context.addLine(to: CGPoint(x: bounds.width, y: y))
        }
        context.strokePath()
        context.restoreGState()
    }

    private func drawSelectionBorder() {
        let rect = selection.insetBy(dx: 0.75, dy: 0.75)
        let path = NSBezierPath(rect: rect)
        path.lineWidth = 3
        NSColor.black.withAlphaComponent(0.45).setStroke()
        path.stroke()
        path.lineWidth = 1.5
        NSColor.white.setStroke()
        path.stroke()
    }

    private func drawBadge() {
        let pixelSize = ImageMath.pixelSize(
            for: selection,
            in: bounds,
            imageWidth: snapshot.image.width,
            imageHeight: snapshot.image.height
        )
        let text = "\(pixelSize.width) × \(pixelSize.height)"
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .semibold),
            .foregroundColor: NSColor.white,
        ]
        let textSize = (text as NSString).size(withAttributes: attributes)
        let padding = NSSize(width: 9, height: 5)
        let badgeSize = NSSize(width: ceil(textSize.width) + padding.width * 2, height: ceil(textSize.height) + padding.height * 2)

        var originX = selection.midX - badgeSize.width / 2
        originX = max(6, min(bounds.maxX - badgeSize.width - 6, originX))

        var originY = selection.maxY + 10
        if originY + badgeSize.height > bounds.maxY - 6 {
            originY = max(6, selection.maxY - badgeSize.height - 10)
        }

        let badgeRect = NSRect(x: originX, y: originY, width: badgeSize.width, height: badgeSize.height)
        let path = NSBezierPath(roundedRect: badgeRect, xRadius: 6, yRadius: 6)
        NSColor.black.withAlphaComponent(0.82).setFill()
        path.fill()
        NSColor.white.withAlphaComponent(0.16).setStroke()
        path.lineWidth = 1
        path.stroke()

        let textOrigin = NSPoint(
            x: badgeRect.minX + padding.width,
            y: badgeRect.minY + padding.height
        )
        (text as NSString).draw(at: textOrigin, withAttributes: attributes)
    }

    private func drawHint() {
        let text = "Drag to capture   •   esc to cancel"
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 14, weight: .medium),
            .foregroundColor: NSColor.white.withAlphaComponent(0.95),
            .kern: 0.2,
        ]
        let textSize = (text as NSString).size(withAttributes: attributes)
        let pillSize = NSSize(width: ceil(textSize.width) + 40, height: ceil(textSize.height) + 18)
        let pillRect = NSRect(
            x: bounds.midX - pillSize.width / 2,
            y: bounds.maxY - 86 - pillSize.height,
            width: pillSize.width,
            height: pillSize.height
        )

        let path = NSBezierPath(roundedRect: pillRect, xRadius: pillSize.height / 2, yRadius: pillSize.height / 2)
        NSColor.black.withAlphaComponent(0.74).setFill()
        path.fill()
        NSColor.white.withAlphaComponent(0.14).setStroke()
        path.lineWidth = 1
        path.stroke()

        (text as NSString).draw(
            at: NSPoint(
                x: pillRect.midX - textSize.width / 2,
                y: pillRect.midY - textSize.height / 2
            ),
            withAttributes: attributes
        )
    }

    // MARK: Mouse and keyboard

    private func clampedPoint(for event: NSEvent) -> NSPoint {
        let point = convert(event.locationInWindow, from: nil)
        return NSPoint(
            x: min(max(point.x, 0), bounds.width),
            y: min(max(point.y, 0), bounds.height)
        )
    }

    private func updateSelection(with point: NSPoint) {
        currentPoint = point
        selection = CGRect(
            x: min(startPoint.x, currentPoint.x),
            y: min(startPoint.y, currentPoint.y),
            width: abs(currentPoint.x - startPoint.x),
            height: abs(currentPoint.y - startPoint.y)
        )
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeKey()
        startPoint = clampedPoint(for: event)
        currentPoint = startPoint
        selection = .zero
        isDragging = true
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard isDragging else { return }
        updateSelection(with: clampedPoint(for: event))
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard isDragging else { return }
        updateSelection(with: clampedPoint(for: event))
        isDragging = false

        if selection.width >= 3, selection.height >= 3 {
            onFinish?(selection)
        } else {
            onCancel?()
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        onCancel?()
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 {
            onCancel?()
        } else {
            super.keyDown(with: event)
        }
    }

    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }
}

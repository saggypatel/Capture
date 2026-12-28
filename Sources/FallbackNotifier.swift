import AppKit

/// A clickable floating banner used when system notifications are denied or unavailable.
/// It never steals focus, appears at the top-right of the active screen, and opens the
/// capture preview when clicked.
final class FallbackNotifier {
    static let shared = FallbackNotifier()

    private let panelSize = NSSize(width: 372, height: 86)
    private let autoDismissDelay: TimeInterval = 8

    private var panel: NSPanel?
    private var dismissWorkItem: DispatchWorkItem?
    private var clickHandler: (() -> Void)?

    private init() {}

    func show(title: String, subtitle: String, detail: String, pngData: Data, onClick: @escaping () -> Void) {
        dismiss(animated: false)
        clickHandler = onClick

        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: panelSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.isMovable = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none

        let container = NSView(frame: NSRect(origin: .zero, size: panelSize))
        container.wantsLayer = true
        container.layer?.cornerRadius = 16
        container.layer?.masksToBounds = true

        let effect = NSVisualEffectView(frame: container.bounds)
        effect.autoresizingMask = [.width, .height]
        effect.material = .hudWindow
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.appearance = NSAppearance(named: .darkAqua)
        container.addSubview(effect)

        let thumbnail = NSImageView(frame: NSRect(x: 14, y: (panelSize.height - 56) / 2, width: 92, height: 56))
        thumbnail.image = NSImage(data: pngData)
        thumbnail.imageScaling = .scaleProportionallyUpOrDown
        thumbnail.imageFrameStyle = .none
        thumbnail.wantsLayer = true
        thumbnail.layer?.backgroundColor = NSColor.black.cgColor
        thumbnail.layer?.cornerRadius = 6
        thumbnail.layer?.masksToBounds = true
        thumbnail.layer?.borderWidth = 1
        thumbnail.layer?.borderColor = NSColor.white.withAlphaComponent(0.18).cgColor
        container.addSubview(thumbnail)

        let textX: CGFloat = 120
        let textWidth = panelSize.width - textX - 14

        let titleLabel = makeLabel(
            text: title,
            frame: NSRect(x: textX, y: 52, width: textWidth, height: 18),
            font: .systemFont(ofSize: 13, weight: .semibold),
            color: .white
        )
        let subtitleLabel = makeLabel(
            text: subtitle,
            frame: NSRect(x: textX, y: 33, width: textWidth, height: 16),
            font: .systemFont(ofSize: 11.5, weight: .medium),
            color: NSColor.white.withAlphaComponent(0.86)
        )
        let detailLabel = makeLabel(
            text: detail,
            frame: NSRect(x: textX, y: 15, width: textWidth, height: 15),
            font: .systemFont(ofSize: 11, weight: .regular),
            color: NSColor.white.withAlphaComponent(0.6)
        )
        container.addSubview(titleLabel)
        container.addSubview(subtitleLabel)
        container.addSubview(detailLabel)

        let border = NSView(frame: container.bounds)
        border.autoresizingMask = [.width, .height]
        border.wantsLayer = true
        border.layer?.cornerRadius = 16
        border.layer?.borderWidth = 1
        border.layer?.borderColor = NSColor.white.withAlphaComponent(0.16).cgColor
        container.addSubview(border)

        let clickView = BannerClickView(frame: container.bounds)
        clickView.autoresizingMask = [.width, .height]
        clickView.onClick = { [weak self] in
            self?.handleClick()
        }
        container.addSubview(clickView)

        panel.contentView = container
        panel.setFrameOrigin(originForPanel())
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        panel.invalidateShadow()
        self.panel = panel

        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.18
            panel.animator().alphaValue = 1
        }

        let workItem = DispatchWorkItem { [weak self, weak panel] in
            guard let self, let panel, self.panel === panel else { return }
            self.dismiss(animated: true)
        }
        dismissWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + autoDismissDelay, execute: workItem)
    }

    func dismiss(animated: Bool) {
        dismissWorkItem?.cancel()
        dismissWorkItem = nil
        clickHandler = nil

        guard let panel else { return }
        self.panel = nil

        if animated {
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = 0.22
                panel.animator().alphaValue = 0
            }, completionHandler: {
                panel.orderOut(nil)
                panel.close()
            })
        } else {
            panel.orderOut(nil)
            panel.close()
        }
    }

    private func handleClick() {
        let action = clickHandler
        dismiss(animated: false)
        action?()
    }

    private func originForPanel() -> NSPoint {
        let screen = NSScreen.main ?? NSScreen.screens.first
        guard let visible = screen?.visibleFrame else { return NSPoint(x: 40, y: 40) }
        return NSPoint(
            x: visible.maxX - panelSize.width - 16,
            y: visible.maxY - panelSize.height - 12
        )
    }

    private func makeLabel(text: String, frame: NSRect, font: NSFont, color: NSColor) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.frame = frame
        label.font = font
        label.textColor = color
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
        label.cell?.truncatesLastVisibleLine = true
        label.drawsBackground = false
        label.isBezeled = false
        label.isEditable = false
        label.isSelectable = false
        return label
    }
}

private final class BannerClickView: NSView {
    var onClick: (() -> Void)?

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }

    override func mouseDown(with event: NSEvent) {
        onClick?()
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }
}

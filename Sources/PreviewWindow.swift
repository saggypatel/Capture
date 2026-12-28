import AppKit
import UniformTypeIdentifiers

/// Lightweight single-window preview for a recent capture. Opened from a notification
/// (system or in-app), the Recent Captures menu, or the fallback banner.
final class PreviewController: NSObject, NSWindowDelegate {
    static let shared = PreviewController()

    private var window: NSWindow?
    private var imageView: NSImageView?
    private var infoLabel: NSTextField?
    private var copyButton: NSButton?
    private var saveButton: NSButton?
    private var revealButton: NSButton?
    private var currentItem: CaptureItem?
    private var copyResetWorkItem: DispatchWorkItem?

    private override init() {
        super.init()
    }

    var isWindowVisible: Bool {
        window?.isVisible ?? false
    }

    func show(item: CaptureItem) {
        currentItem = item
        let window = makeWindowIfNeeded()
        refreshUI()
        AppActivation.activate()
        window.makeKeyAndOrderFront(nil)
    }

    /// Saves the given capture using a Save As panel. If its preview is open, it is updated.
    func saveAs(for item: CaptureItem) {
        if currentItem?.id == item.id {
            currentItem = CaptureStore.shared.item(withID: item.id) ?? item
        }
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

    // MARK: - Window construction

    private func makeWindowIfNeeded() -> NSWindow {
        if let window { return window }

        let contentRect = NSRect(x: 0, y: 0, width: 760, height: 560)
        let newWindow = NSWindow(
            contentRect: contentRect,
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        newWindow.title = "Capture Preview"
        newWindow.isReleasedWhenClosed = false
        newWindow.minSize = NSSize(width: 520, height: 380)
        newWindow.tabbingMode = .disallowed
        newWindow.delegate = self

        let root = NSView(frame: contentRect)
        root.autoresizingMask = [.width, .height]
        newWindow.contentView = root

        let imageView = NSImageView()
        imageView.translatesAutoresizingMaskIntoConstraints = false
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.imageAlignment = .alignCenter
        imageView.imageFrameStyle = .none
        imageView.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        imageView.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        root.addSubview(imageView)

        let infoLabel = NSTextField(labelWithString: "")
        infoLabel.font = NSFont.systemFont(ofSize: 12)
        infoLabel.textColor = .secondaryLabelColor
        infoLabel.lineBreakMode = .byTruncatingMiddle
        infoLabel.maximumNumberOfLines = 1
        infoLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        infoLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let copyButton = NSButton(title: "Copy Again", target: self, action: #selector(copyAgain))
        copyButton.bezelStyle = .rounded
        copyButton.keyEquivalent = "c"
        copyButton.toolTip = "Copy this capture to the clipboard (⌘C)"

        let saveButton = NSButton(title: "Save As…", target: self, action: #selector(saveAsAction))
        saveButton.bezelStyle = .rounded
        saveButton.keyEquivalent = "s"
        saveButton.toolTip = "Save this capture as a PNG file (⌘S)"

        let revealButton = NSButton(title: "Reveal in Finder", target: self, action: #selector(revealAction))
        revealButton.bezelStyle = .rounded
        revealButton.toolTip = "Show the saved PNG in Finder"

        let buttons = NSStackView(views: [revealButton, saveButton, copyButton])
        buttons.orientation = .horizontal
        buttons.spacing = 8
        buttons.alignment = .centerY
        buttons.setHuggingPriority(.required, for: .horizontal)

        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)

        let bottomBar = NSStackView(views: [infoLabel, spacer, buttons])
        bottomBar.translatesAutoresizingMaskIntoConstraints = false
        bottomBar.orientation = .horizontal
        bottomBar.alignment = .centerY
        bottomBar.spacing = 12
        root.addSubview(bottomBar)

        NSLayoutConstraint.activate([
            imageView.topAnchor.constraint(equalTo: root.topAnchor, constant: 16),
            imageView.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            imageView.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            imageView.bottomAnchor.constraint(equalTo: bottomBar.topAnchor, constant: -12),

            bottomBar.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 18),
            bottomBar.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -18),
            bottomBar.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -14),
        ])

        self.window = newWindow
        self.imageView = imageView
        self.infoLabel = infoLabel
        self.copyButton = copyButton
        self.saveButton = saveButton
        self.revealButton = revealButton
        newWindow.center()
        return newWindow
    }

    private func refreshUI() {
        guard let item = currentItem else { return }
        imageView?.image = NSImage(data: item.pngData)
        if let window, !window.isVisible {
            window.title = "Capture Preview"
        }
        updateInfo()
        copyButton?.title = "Copy Again"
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

    // MARK: - Actions

    @objc private func copyAgain() {
        guard let item = itemForCurrentSelection() else { return }
        if Clipboard.copy(pngData: item.pngData) {
            copyButton?.title = "Copied ✓"
            copyResetWorkItem?.cancel()
            let work = DispatchWorkItem { [weak self] in
                self?.copyButton?.title = "Copy Again"
            }
            copyResetWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.4, execute: work)
        } else {
            presentError("Could not copy the capture to the clipboard.")
        }
    }

    @objc private func saveAsAction() {
        guard let item = itemForCurrentSelection() else { return }
        beginSavePanel(for: item)
    }

    @objc private func revealAction() {
        guard let item = itemForCurrentSelection(),
              let url = item.savedURL,
              FileManager.default.fileExists(atPath: url.path) else {
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    private func beginSavePanel(for item: CaptureItem) {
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

        // A borderless agent has no Window menu; make sure it is frontmost before showing the panel.
        AppActivation.activate()
        let response = panel.runModal()
        guard response == .OK, let url = panel.url else { return }

        do {
            try item.pngData.write(to: url, options: .atomic)
        } catch {
            presentError(
                "Could not save the capture.",
                informative: "\(url.path)\n\n\(error.localizedDescription)"
            )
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
        if let informative {
            alert.informativeText = informative
        }
        alert.addButton(withTitle: "OK")
        AppActivation.activate()
        alert.runModal()
    }

    // MARK: - NSWindowDelegate

    func windowWillClose(_ notification: Notification) {
        copyResetWorkItem?.cancel()
        copyResetWorkItem = nil
    }
}

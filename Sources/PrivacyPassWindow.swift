import AppKit

/// Review UI for local OCR findings. It never displays recognized secret text, only the
/// category and confidence, and its safe-copy action performs a fresh scan before copying.
final class PrivacyPassWindowController: NSObject, NSWindowDelegate {
    private weak var annotationView: AnnotationView?
    private var window: NSWindow?
    private var statusLabel: NSTextField?
    private var findingsScrollView: NSScrollView?
    private var findingsStack: NSStackView?
    private var applyButton: NSButton?
    private var safeCopyButton: NSButton?
    private var findings: [PrivacyFinding] = []
    private var rowButtons: [UUID: NSButton] = [:]
    private var scanGeneration = 0
    private var scanRevision: UInt64?
    private var onSafeCopy: (() -> Bool)?

    func show(annotationView: AnnotationView, onSafeCopy: @escaping () -> Bool) {
        self.annotationView = annotationView
        self.onSafeCopy = onSafeCopy
        let window = makeWindowIfNeeded()
        AppActivation.activate()
        window.makeKeyAndOrderFront(nil)
        scanCurrentImage()
    }

    private func makeWindowIfNeeded() -> NSWindow {
        if let window { return window }

        let contentRect = NSRect(x: 0, y: 0, width: 620, height: 550)
        let newWindow = NSWindow(contentRect: contentRect,
                                 styleMask: [.titled, .closable, .resizable],
                                 backing: .buffered, defer: false)
        newWindow.title = "Privacy Pass"
        newWindow.isReleasedWhenClosed = false
        newWindow.minSize = NSSize(width: 540, height: 440)
        newWindow.tabbingMode = .disallowed
        newWindow.delegate = self

        let title = NSTextField(labelWithString: "Review sensitive text")
        title.font = .systemFont(ofSize: 20, weight: .semibold)

        let explanation = NSTextField(wrappingLabelWithString:
            "Capture scans locally on this Mac. Select findings to cover with opaque black masks in the flattened copy. Safe Copy rescans before copying. Detection can miss text, so inspect the image. Capture already copied the original; clipboard-manager history, Recents, and any auto-saved file are not erased.")
        explanation.font = .systemFont(ofSize: 12)
        explanation.textColor = .secondaryLabelColor
        explanation.maximumNumberOfLines = 0

        let status = NSTextField(labelWithString: "Ready to scan")
        status.font = .systemFont(ofSize: 12, weight: .medium)
        status.textColor = .secondaryLabelColor
        status.maximumNumberOfLines = 2
        self.statusLabel = status

        let scrollView = NSScrollView()
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.borderType = .bezelBorder
        scrollView.autohidesScrollers = true
        self.findingsScrollView = scrollView

        let findingsStack = NSStackView(frame: NSRect(x: 0, y: 0, width: 560, height: 1))
        findingsStack.orientation = .vertical
        findingsStack.alignment = .leading
        findingsStack.spacing = 4
        findingsStack.edgeInsets = NSEdgeInsets(top: 10, left: 10, bottom: 10, right: 10)
        findingsStack.autoresizingMask = [.width]
        scrollView.documentView = findingsStack
        self.findingsStack = findingsStack

        let rescanButton = NSButton(title: "Rescan", target: self, action: #selector(rescanAction))
        rescanButton.bezelStyle = .rounded
        let applyButton = NSButton(title: "Apply Redactions", target: self, action: #selector(applySelectedRedactions))
        applyButton.bezelStyle = .rounded
        let safeCopyButton = NSButton(title: "Safe Copy", target: self, action: #selector(safeCopyAction))
        safeCopyButton.bezelStyle = .rounded
        safeCopyButton.keyEquivalent = "\r"
        safeCopyButton.isEnabled = false
        let closeButton = NSButton(title: "Close", target: self, action: #selector(closeAction))
        closeButton.bezelStyle = .rounded
        self.applyButton = applyButton
        self.safeCopyButton = safeCopyButton

        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let buttons = NSStackView(views: [rescanButton, spacer, applyButton, safeCopyButton, closeButton])
        buttons.orientation = .horizontal
        buttons.alignment = .centerY
        buttons.spacing = 8

        let stack = NSStackView(views: [title, explanation, status, scrollView, buttons])
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.setCustomSpacing(14, after: status)
        newWindow.contentView = NSView(frame: contentRect)
        guard let root = newWindow.contentView else { fatalError("Privacy Pass window has no content view") }
        root.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: root.topAnchor, constant: 18),
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -18),
            title.widthAnchor.constraint(equalTo: stack.widthAnchor),
            explanation.widthAnchor.constraint(equalTo: stack.widthAnchor),
            status.widthAnchor.constraint(equalTo: stack.widthAnchor),
            scrollView.widthAnchor.constraint(equalTo: stack.widthAnchor),
            scrollView.heightAnchor.constraint(greaterThanOrEqualToConstant: 220),
            scrollView.heightAnchor.constraint(lessThanOrEqualToConstant: 310),
            buttons.widthAnchor.constraint(equalTo: stack.widthAnchor),
            buttons.heightAnchor.constraint(equalToConstant: 32),
        ])

        self.window = newWindow
        newWindow.center()
        return newWindow
    }

    private func scanCurrentImage(copyIfClear: Bool = false) {
        guard let annotationView, let image = annotationView.flattenedContentImage() else {
            statusLabel?.stringValue = "Could not prepare the image for scanning."
            safeCopyButton?.isEnabled = false
            return
        }

        let revision = annotationView.contentRevision
        annotationView.setPrivacyPreviewFindings([])
        scanRevision = nil
        scanGeneration += 1
        let generation = scanGeneration
        statusLabel?.stringValue = "Scanning image text locally…"
        applyButton?.isEnabled = false
        safeCopyButton?.isEnabled = false
        findings = []
        rowButtons.removeAll()
        reloadFindings()

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Result { try PrivacyScanner.scan(image) }
            DispatchQueue.main.async {
                guard let self, generation == self.scanGeneration else { return }
                guard self.annotationView?.contentRevision == revision else {
                    self.scanCurrentImage(copyIfClear: copyIfClear)
                    return
                }
                self.scanRevision = revision
                self.applyButton?.isEnabled = true
                switch result {
                case .success(let findings):
                    self.findings = findings
                    self.annotationView?.setPrivacyPreviewFindings(findings)
                    self.reloadFindings()
                    if findings.isEmpty {
                        self.statusLabel?.stringValue = "No sensitive text was detected. Review the image anyway before sharing."
                        self.safeCopyButton?.isEnabled = true
                        if copyIfClear {
                            if self.onSafeCopy?() == true {
                                self.statusLabel?.stringValue = "Sanitized image copied. The original remains in Recents/auto-save; external clipboard history is not cleared."
                            } else {
                                self.statusLabel?.stringValue = "The scan was clear, but the image could not be copied."
                            }
                        }
                    } else {
                        self.statusLabel?.stringValue = "Found \(findings.count) possible sensitive text region\(findings.count == 1 ? "" : "s"). Select regions to redact, then rescan."
                        self.safeCopyButton?.isEnabled = false
                    }
                case .failure(let error):
                    self.statusLabel?.stringValue = "Local scan failed: \(error.localizedDescription)"
                    self.findings = []
                    self.annotationView?.setPrivacyPreviewFindings([])
                    self.reloadFindings()
                    self.safeCopyButton?.isEnabled = false
                }
            }
        }
    }

    private func reloadFindings() {
        guard let findingsStack, let findingsScrollView else { return }
        for view in findingsStack.arrangedSubviews {
            findingsStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        rowButtons.removeAll()

        if findings.isEmpty {
            let empty = NSTextField(wrappingLabelWithString: "No review items to show. Use Rescan after changing the image.")
            empty.font = .systemFont(ofSize: 12)
            empty.textColor = .secondaryLabelColor
            empty.maximumNumberOfLines = 0
            empty.widthAnchor.constraint(equalToConstant: 500).isActive = true
            findingsStack.addArrangedSubview(empty)
        } else {
            for finding in findings {
                let confidence = Int((finding.confidence * 100).rounded())
                let x = Int((finding.bounds.midX * 100).rounded())
                let y = Int((finding.bounds.midY * 100).rounded())
                let checkbox = NSButton(checkboxWithTitle: "\(finding.title)  ·  \(confidence)%  ·  near \(x)%, \(y)%",
                                        target: self, action: #selector(findingSelectionChanged(_:)))
                checkbox.state = .on
                checkbox.toolTip = "Redaction covers this entire text line; OCR text is not shown or stored."
                checkbox.setAccessibilityLabel("Redact \(finding.title), confidence \(confidence) percent")
                checkbox.controlSize = .regular
                checkbox.widthAnchor.constraint(equalToConstant: 500).isActive = true
                checkbox.heightAnchor.constraint(equalToConstant: 30).isActive = true
                rowButtons[finding.id] = checkbox
                findingsStack.addArrangedSubview(checkbox)
            }
        }

        let width = max(1, findingsScrollView.contentSize.width)
        let height = max(48, CGFloat(max(1, findingsStack.arrangedSubviews.count)) * 36 + 20)
        findingsStack.setFrameSize(NSSize(width: width, height: height))
    }

    @objc private func findingSelectionChanged(_ sender: NSButton) {
        let selected = findings.filter { rowButtons[$0.id]?.state == .on }
        annotationView?.setPrivacyPreviewFindings(selected)
    }

    @objc private func rescanAction() { scanCurrentImage() }

    @objc private func applySelectedRedactions() {
        guard scanRevision == annotationView?.contentRevision else {
            statusLabel?.stringValue = "The image changed after scanning. Refreshing findings…"
            scanCurrentImage()
            return
        }
        let selected = findings.filter { rowButtons[$0.id]?.state == .on }
        guard !selected.isEmpty else {
            statusLabel?.stringValue = "Select at least one finding to redact."
            return
        }
        annotationView?.addPrivacyRedactions(selected)
        statusLabel?.stringValue = "Opaque masks added. Scanning the flattened copy…"
        scanCurrentImage()
    }

    @objc private func safeCopyAction() {
        // Always rescan current pixels at the moment of copying; never trust stale results.
        scanCurrentImage(copyIfClear: true)
    }

    @objc private func closeAction() { window?.close() }

    func windowWillClose(_ notification: Notification) {
        scanGeneration += 1
        annotationView?.setPrivacyPreviewFindings([])
    }
}

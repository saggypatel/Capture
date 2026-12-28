import AppKit
import CoreGraphics

/// Preferences / onboarding window. Also the first-launch surface describing the shortcut,
/// auto-save (off by default), save folder, and permission status.
final class PreferencesController: NSObject, NSWindowDelegate {
    private let hotKeyManager: HotKeyManager

    private var window: NSWindow?
    private var keyCap: KeyCapView?
    private var shortcutStatusLabel: NSTextField?
    private var autoSaveCheckbox: NSButton?
    private var folderLabel: NSTextField?
    private var resetFolderButton: NSButton?
    private var screenStatusLabel: NSTextField?
    private var requestScreenButton: NSButton?
    private var notificationStatusLabel: NSTextField?
    private var requestNotificationButton: NSButton?

    init(hotKeyManager: HotKeyManager) {
        self.hotKeyManager = hotKeyManager
        super.init()

        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(hotKeyStatusChanged), name: .captureHotKeyStatusDidChange, object: nil)
        center.addObserver(self, selector: #selector(preferencesChanged), name: .capturePreferencesDidChange, object: nil)
        center.addObserver(self, selector: #selector(notificationSettingsChanged), name: .captureNotificationSettingsDidChange, object: nil)
        center.addObserver(self, selector: #selector(screenRecordingStateChanged), name: .captureScreenRecordingStateDidChange, object: nil)
        center.addObserver(self, selector: #selector(applicationDidBecomeActive), name: NSApplication.didBecomeActiveNotification, object: nil)
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    func show() {
        let window = makeWindowIfNeeded()
        refreshShortcut()
        refreshPreferences()
        refreshPermissions()
        AppActivation.activate()
        window.makeKeyAndOrderFront(nil)
        NotificationManager.shared.refreshSettings()
    }

    // MARK: - Window construction

    private func makeWindowIfNeeded() -> NSWindow {
        if let window { return window }

        let contentSize = NSSize(width: 580, height: 706)
        let newWindow = NSWindow(
            contentRect: NSRect(origin: .zero, size: contentSize),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        newWindow.title = "Capture Preferences"
        newWindow.isReleasedWhenClosed = false
        newWindow.tabbingMode = .disallowed
        newWindow.delegate = self

        let root = NSView(frame: NSRect(origin: .zero, size: contentSize))
        root.autoresizingMask = [.width, .height]
        newWindow.contentView = root

        let stack = NSStackView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 16
        root.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: root.topAnchor, constant: 20),
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -24),
        ])

        // Header
        let header = makeHeader()
        stack.addArrangedSubview(header)
        header.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        // Global shortcut
        stack.addArrangedSubview(makeSectionTitle("GLOBAL SHORTCUT"))
        let shortcutCard = makeCard(content: makeShortcutContent())
        stack.addArrangedSubview(shortcutCard)
        shortcutCard.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        // Saving
        stack.addArrangedSubview(makeSectionTitle("SAVING"))
        let savingCard = makeCard(content: makeSavingContent())
        stack.addArrangedSubview(savingCard)
        savingCard.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        // Permissions
        stack.addArrangedSubview(makeSectionTitle("PERMISSIONS"))
        let permissionsCard = makeCard(content: makePermissionsContent())
        stack.addArrangedSubview(permissionsCard)
        permissionsCard.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        // Footer
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        let footer = makeWrappingLabel(
            "Recent captures stay in memory only. Nothing is written to disk unless auto-save is on or you choose Save As…. Capture \(version)",
            font: .systemFont(ofSize: 11),
            color: .tertiaryLabelColor
        )
        stack.addArrangedSubview(footer)
        footer.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        self.window = newWindow
        newWindow.center()
        return newWindow
    }

    private func makeHeader() -> NSView {
        let header = NSView()
        header.translatesAutoresizingMaskIntoConstraints = false

        let icon = NSImageView()
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.image = NSApp.applicationIconImage ?? NSImage(named: NSImage.applicationIconName) ?? NSImage()
        icon.imageScaling = .scaleProportionallyUpOrDown
        header.addSubview(icon)

        let title = NSTextField(labelWithString: "Capture")
        title.font = NSFont.systemFont(ofSize: 22, weight: .bold)
        title.textColor = .labelColor

        let subtitle = makeWrappingLabel(
            "Press the shortcut, drag an area, and the screenshot is copied to the clipboard.",
            font: .systemFont(ofSize: 12),
            color: .secondaryLabelColor
        )

        let textStack = NSStackView(views: [title, subtitle])
        textStack.translatesAutoresizingMaskIntoConstraints = false
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 3
        header.addSubview(textStack)

        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            icon.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 60),
            icon.heightAnchor.constraint(equalToConstant: 60),

            textStack.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 14),
            textStack.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            textStack.centerYAnchor.constraint(equalTo: header.centerYAnchor),

            header.topAnchor.constraint(equalTo: icon.topAnchor),
            header.bottomAnchor.constraint(equalTo: icon.bottomAnchor),
            header.heightAnchor.constraint(greaterThanOrEqualToConstant: 60),
        ])
        return header
    }

    private func makeSectionTitle(_ title: String) -> NSTextField {
        let label = NSTextField(labelWithString: title)
        label.font = NSFont.systemFont(ofSize: 11, weight: .semibold)
        label.textColor = .secondaryLabelColor
        return label
    }

    private func makeCard(content: NSView) -> NSBox {
        let box = NSBox()
        box.translatesAutoresizingMaskIntoConstraints = false
        box.boxType = .custom
        box.titlePosition = .noTitle
        box.cornerRadius = 10
        box.borderWidth = 1
        box.borderColor = .separatorColor
        box.fillColor = .controlBackgroundColor
        box.contentViewMargins = .zero

        content.translatesAutoresizingMaskIntoConstraints = false
        let container = box.contentView ?? box
        container.addSubview(content)
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: container.topAnchor, constant: 12),
            content.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 14),
            content.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -14),
            content.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -12),
        ])
        return box
    }

    private func makeShortcutContent() -> NSView {
        let keyCap = KeyCapView()
        keyCap.translatesAutoresizingMaskIntoConstraints = false
        keyCap.setContentHuggingPriority(.required, for: .horizontal)
        keyCap.setContentCompressionResistancePriority(.required, for: .horizontal)
        self.keyCap = keyCap

        let status = makeWrappingLabel("", font: .systemFont(ofSize: 12), color: .secondaryLabelColor)
        status.preferredMaxLayoutWidth = 350
        status.setContentHuggingPriority(.defaultLow, for: .horizontal)
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        self.shortcutStatusLabel = status

        let row = NSStackView(views: [keyCap, status])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 14
        return row
    }

    private func makeSavingContent() -> NSView {
        let checkbox = NSButton(
            checkboxWithTitle: "Automatically save new captures",
            target: self,
            action: #selector(autoSaveToggled(_:))
        )
        checkbox.font = NSFont.systemFont(ofSize: 13, weight: .medium)
        self.autoSaveCheckbox = checkbox

        let caption = makeWrappingLabel(
            "Off by default. Every capture is copied to the clipboard; turn this on only if you want PNG files saved automatically.",
            font: .systemFont(ofSize: 11.5),
            color: .secondaryLabelColor
        )

        let folderLabel = NSTextField(labelWithString: "")
        folderLabel.font = NSFont.systemFont(ofSize: 12)
        folderLabel.textColor = .secondaryLabelColor
        folderLabel.lineBreakMode = .byTruncatingMiddle
        folderLabel.maximumNumberOfLines = 1
        folderLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        folderLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        self.folderLabel = folderLabel

        let resetButton = NSButton(title: "Default", target: self, action: #selector(resetFolder))
        resetButton.bezelStyle = .rounded
        resetButton.controlSize = .small
        resetButton.font = NSFont.systemFont(ofSize: 12)
        resetButton.toolTip = "Use ~/Pictures/Capture again"
        self.resetFolderButton = resetButton

        let chooseButton = NSButton(title: "Choose…", target: self, action: #selector(chooseFolder))
        chooseButton.bezelStyle = .rounded
        chooseButton.controlSize = .small
        chooseButton.font = NSFont.systemFont(ofSize: 12)
        chooseButton.setContentHuggingPriority(.required, for: .horizontal)

        let folderRow = NSStackView(views: [folderLabel, resetButton, chooseButton])
        folderRow.translatesAutoresizingMaskIntoConstraints = false
        folderRow.orientation = .horizontal
        folderRow.alignment = .centerY
        folderRow.spacing = 8

        let stack = NSStackView(views: [checkbox, caption, folderRow])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 7
        stack.setCustomSpacing(10, after: caption)

        caption.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        folderRow.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        return stack
    }

    private func makePermissionsContent() -> NSView {
        let screenStatus = makeStatusLabel()
        self.screenStatusLabel = screenStatus

        let screenHeader = makeTitleStatusRow(title: "Screen Recording", status: screenStatus)
        let screenCaption = makeWrappingLabel(
            "Required to capture the screen. Enable Capture in System Settings → Privacy & Security → Screen Recording. After an update, remove and re-add Capture if captures are still blocked.",
            font: .systemFont(ofSize: 11.5),
            color: .secondaryLabelColor
        )

        let requestScreen = NSButton(title: "Request Access", target: self, action: #selector(requestScreenRecording))
        styleSecondaryButton(requestScreen)
        self.requestScreenButton = requestScreen

        let openScreenSettings = NSButton(title: "Open Settings…", target: self, action: #selector(openScreenRecordingSettings))
        styleSecondaryButton(openScreenSettings)

        let screenButtons = NSStackView(views: [requestScreen, openScreenSettings])
        screenButtons.orientation = .horizontal
        screenButtons.spacing = 8
        screenButtons.alignment = .centerY

        let separator = NSBox()
        separator.boxType = .separator
        separator.translatesAutoresizingMaskIntoConstraints = false

        let notificationStatus = makeStatusLabel()
        self.notificationStatusLabel = notificationStatus
        let notificationHeader = makeTitleStatusRow(title: "Notifications", status: notificationStatus)
        let notificationCaption = makeWrappingLabel(
            "Every screenshot sends a notification that reopens it. If notifications are off, a clickable in-app banner is shown instead.",
            font: .systemFont(ofSize: 11.5),
            color: .secondaryLabelColor
        )

        let requestNotifications = NSButton(title: "Allow Notifications", target: self, action: #selector(requestNotifications))
        styleSecondaryButton(requestNotifications)
        self.requestNotificationButton = requestNotifications

        let openNotificationSettings = NSButton(title: "Open Settings…", target: self, action: #selector(openNotificationSettings))
        styleSecondaryButton(openNotificationSettings)

        let notificationButtons = NSStackView(views: [requestNotifications, openNotificationSettings])
        notificationButtons.orientation = .horizontal
        notificationButtons.spacing = 8
        notificationButtons.alignment = .centerY

        let stack = NSStackView(views: [
            screenHeader, screenCaption, screenButtons,
            separator,
            notificationHeader, notificationCaption, notificationButtons,
        ])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 7
        stack.setCustomSpacing(12, after: screenButtons)
        stack.setCustomSpacing(12, after: separator)

        for view in [screenHeader, screenCaption, screenButtons, separator, notificationHeader, notificationCaption, notificationButtons] {
            view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        separator.heightAnchor.constraint(equalToConstant: 1).isActive = true
        return stack
    }

    private func makeTitleStatusRow(title: String, status: NSTextField) -> NSView {
        let titleLabel = NSTextField(labelWithString: title)
        titleLabel.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        titleLabel.textColor = .labelColor

        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)

        let row = NSStackView(views: [titleLabel, spacer, status])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 8
        return row
    }

    private func makeStatusLabel() -> NSTextField {
        let label = NSTextField(labelWithString: "")
        label.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        label.textColor = .secondaryLabelColor
        label.alignment = .right
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return label
    }

    private func styleSecondaryButton(_ button: NSButton) {
        button.bezelStyle = .rounded
        button.controlSize = .small
        button.font = NSFont.systemFont(ofSize: 12)
    }

    private func makeWrappingLabel(_ text: String, font: NSFont, color: NSColor) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = font
        label.textColor = color
        label.isSelectable = false
        label.isEditable = false
        label.drawsBackground = false
        label.isBezeled = false
        label.maximumNumberOfLines = 0
        label.lineBreakMode = .byWordWrapping
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.setContentHuggingPriority(.defaultLow, for: .horizontal)
        return label
    }

    // MARK: - Refreshing

    private func refreshShortcut() {
        keyCap?.text = hotKeyManager.activeCombo?.display ?? "—"
        shortcutStatusLabel?.stringValue = hotKeyManager.statusMessage
    }

    private func refreshPreferences() {
        autoSaveCheckbox?.state = Preferences.autoSaveEnabled ? .on : .off
        folderLabel?.stringValue = Preferences.abbreviatedPath(Preferences.saveDirectoryURL)
        folderLabel?.toolTip = Preferences.saveDirectoryURL.path
        resetFolderButton?.isEnabled = Preferences.usesCustomSaveDirectory
    }

    private func refreshPermissions() {
        let preflightGranted = ScreenRecordingState.preflightGranted
        let screenGranted = preflightGranted
        screenStatusLabel?.stringValue = screenGranted ? "Granted" : "Not granted"
        screenStatusLabel?.textColor = screenGranted ? .systemGreen : .systemOrange
        requestScreenButton?.isEnabled = !screenGranted

        let notificationManager = NotificationManager.shared
        let status = notificationManager.authorizationStatus
        notificationStatusLabel?.stringValue = notificationManager.authorizationSummary
        switch status {
        case .authorized, .provisional:
            notificationStatusLabel?.textColor = .systemGreen
        case .denied:
            notificationStatusLabel?.textColor = .systemOrange
        case .notDetermined:
            notificationStatusLabel?.textColor = .secondaryLabelColor
        default:
            notificationStatusLabel?.textColor = .systemOrange
        }
        requestNotificationButton?.isEnabled = status == .notDetermined
    }

    // MARK: - Actions

    @objc private func hotKeyStatusChanged() {
        refreshShortcut()
    }

    @objc private func preferencesChanged() {
        refreshPreferences()
    }

    @objc private func notificationSettingsChanged() {
        refreshPermissions()
    }

    @objc private func screenRecordingStateChanged() {
        refreshPermissions()
    }

    @objc private func applicationDidBecomeActive() {
        refreshPermissions()
    }

    func windowDidBecomeKey(_ notification: Notification) {
        refreshShortcut()
        refreshPreferences()
        refreshPermissions()
        NotificationManager.shared.refreshSettings()
    }

    @objc private func autoSaveToggled(_ sender: NSButton) {
        Preferences.autoSaveEnabled = (sender.state == .on)
    }

    @objc private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.title = "Choose Save Folder"
        panel.message = "Choose where Capture saves screenshots."
        panel.prompt = "Choose"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true

        var directory = Preferences.saveDirectoryURL
        while !FileManager.default.fileExists(atPath: directory.path), directory.path != "/" {
            directory = directory.deletingLastPathComponent()
        }
        panel.directoryURL = directory

        if panel.runModal() == .OK, let url = panel.url {
            Preferences.setSaveDirectory(url)
        }
    }

    @objc private func resetFolder() {
        Preferences.resetSaveDirectory()
    }

    @objc private func requestScreenRecording() {
        _ = CGRequestScreenCaptureAccess()
        refreshPermissions()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            self?.refreshPermissions()
        }
    }

    @objc private func openScreenRecordingSettings() {
        SystemSettings.openScreenRecording()
    }

    @objc private func requestNotifications() {
        NotificationManager.shared.requestAuthorizationIfNeeded()
    }

    @objc private func openNotificationSettings() {
        SystemSettings.openNotifications()
    }
}

/// Small keycap-style badge for showing the active global shortcut.
private final class KeyCapView: NSView {
    var text: String = "" {
        didSet {
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
    }

    private var font: NSFont { NSFont.monospacedSystemFont(ofSize: 17, weight: .semibold) }

    override var intrinsicContentSize: NSSize {
        let textSize = (text as NSString).size(withAttributes: [.font: font])
        return NSSize(width: ceil(textSize.width) + 30, height: 36)
    }

    override func draw(_ dirtyRect: NSRect) {
        let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let path = NSBezierPath(roundedRect: rect, xRadius: 8, yRadius: 8)
        NSColor.labelColor.withAlphaComponent(0.07).setFill()
        path.fill()
        NSColor.separatorColor.setStroke()
        path.lineWidth = 1
        path.stroke()

        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor.labelColor,
        ]
        let textSize = (text as NSString).size(withAttributes: attributes)
        let origin = NSPoint(
            x: bounds.midX - textSize.width / 2,
            y: bounds.midY - textSize.height / 2
        )
        (text as NSString).draw(at: origin, withAttributes: attributes)
    }
}

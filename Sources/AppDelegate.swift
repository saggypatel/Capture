import AppKit
import Carbon
import CoreGraphics

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let hotKeyManager = HotKeyManager()
    private let overlayController = OverlayController()
    private let previewController = PreviewController.shared
    private let store = CaptureStore.shared

    private var preferencesController: PreferencesController!
    private var statusItem: NSStatusItem?
    private var isCapturing = false

    // MARK: - Lifecycle

    func applicationWillFinishLaunching(_ notification: Notification) {
        let notifications = NotificationManager.shared
        notifications.bootstrap()
        notifications.onOpenCapture = { [weak self] id, savedPath in
            self?.openCapture(id: id, savedPath: savedPath)
        }
        notifications.onCopyCapture = { id in
            guard let item = CaptureStore.shared.item(withID: id) else { return }
            Clipboard.copy(pngData: item.pngData)
        }
        notifications.onSaveCapture = { [weak self] id in
            guard let item = CaptureStore.shared.item(withID: id) else {
                self?.presentMissingCaptureAlert()
                return
            }
            self?.previewController.saveAs(for: item)
        }
        notifications.onRevealCapture = { [weak self] id, savedPath in
            if let item = CaptureStore.shared.item(withID: id) {
                self?.previewController.revealInFinder(for: item)
            } else if let savedPath, FileManager.default.fileExists(atPath: savedPath) {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: savedPath)])
            } else {
                self?.presentMissingCaptureAlert()
            }
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        preferencesController = PreferencesController(hotKeyManager: hotKeyManager)

        hotKeyManager.onTrigger = { [weak self] in
            self?.startCapture()
        }
        hotKeyManager.register()

        setupStatusItem()

        let defaults = UserDefaults.standard
        let isFirstLaunch = !defaults.bool(forKey: Preferences.firstLaunchShownKey)
        if isFirstLaunch {
            defaults.set(true, forKey: Preferences.firstLaunchShownKey)
            preferencesController.show()
        }

        NotificationManager.shared.requestAuthorizationIfNeeded()
    }

    func applicationWillTerminate(_ notification: Notification) {
        hotKeyManager.unregister()
        FallbackNotifier.shared.dismiss(animated: false)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    // MARK: - Status item and menu

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            button.image = Self.loadMenuBarIcon()
            button.imagePosition = .imageOnly
            button.toolTip = statusItemToolTip()
            button.setAccessibilityLabel("Capture")
        }

        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        item.menu = menu
        statusItem = item
    }

    private func statusItemToolTip() -> String {
        if let shortcut = hotKeyManager.activeCombo?.display {
            return "Capture — press \(shortcut) to snip"
        }
        return "Capture — click to open the menu"
    }

    private static func loadMenuBarIcon() -> NSImage? {
        let image = NSImage(named: "MenuBarIcon")
            ?? Bundle.main.url(forResource: "MenuBarIcon", withExtension: "png").flatMap { NSImage(contentsOf: $0) }
        guard let image else { return nil }
        image.isTemplate = true
        image.size = NSSize(width: 18, height: 18)
        return image
    }

    func menuWillOpen(_ menu: NSMenu) {
        menu.removeAllItems()

        let activeCombo = hotKeyManager.activeCombo
        let captureItem = NSMenuItem(
            title: "Capture Region",
            action: #selector(captureFromMenu),
            keyEquivalent: activeCombo == nil ? "" : "s"
        )
        captureItem.keyEquivalentModifierMask = activeCombo?.menuModifierFlags ?? [.command, .shift]
        captureItem.target = self
        captureItem.toolTip = "Select an area of the screen to copy to the clipboard"
        menu.addItem(captureItem)

        menu.addItem(.separator())

        let recentParent = NSMenuItem(title: "Recent Captures", action: nil, keyEquivalent: "")
        recentParent.submenu = makeRecentCapturesMenu()
        menu.addItem(recentParent)

        menu.addItem(.separator())

        let preferencesItem = NSMenuItem(title: "Preferences…", action: #selector(showPreferences), keyEquivalent: ",")
        preferencesItem.target = self
        menu.addItem(preferencesItem)

        let quitItem = NSMenuItem(title: "Quit Capture", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem?.button?.toolTip = statusItemToolTip()
    }

    private func makeRecentCapturesMenu() -> NSMenu {
        let menu = NSMenu(title: "Recent Captures")
        menu.autoenablesItems = false

        let items = store.items
        if items.isEmpty {
            let empty = NSMenuItem(title: "No recent captures", action: nil, keyEquivalent: "")
            empty.isEnabled = false
            menu.addItem(empty)
            return menu
        }

        for item in items {
            let time = CaptureNaming.timeFormatter.string(from: item.createdAt)
            var title = "\(time)  •  \(item.pixelWidth) × \(item.pixelHeight) px"
            if item.savedURL != nil {
                title += "  •  Saved"
            }
            let menuItem = NSMenuItem(title: title, action: #selector(openRecentCapture(_:)), keyEquivalent: "")
            menuItem.target = self
            menuItem.representedObject = item.id.uuidString
            if let savedURL = item.savedURL {
                menuItem.toolTip = "Saved to \(Preferences.abbreviatedPath(savedURL))"
            } else {
                menuItem.toolTip = "In memory only. Click to preview, copy, or save."
            }
            menu.addItem(menuItem)
        }

        menu.addItem(.separator())
        let clearItem = NSMenuItem(title: "Clear Recent Captures", action: #selector(clearRecentCaptures), keyEquivalent: "")
        clearItem.target = self
        menu.addItem(clearItem)
        return menu
    }

    // MARK: - Capture flow

    @objc private func captureFromMenu() {
        startCapture()
    }

    private func startCapture() {
        guard !isCapturing else { return }
        isCapturing = true

        let preflightGranted = CGPreflightScreenCaptureAccess()
        ScreenCapture.snapshotDisplays(preflightGranted: preflightGranted) { [weak self] result in
            // ScreenCapture guarantees this callback runs on the main queue.
            self?.finishSnapshotPreparation(result, preflightGranted: preflightGranted)
        }
    }

    private func finishSnapshotPreparation(_ result: DisplaySnapshotResult, preflightGranted: Bool) {
        DebugLog.log(
            "startCapture preflight=\(preflightGranted) captureKit=\(result.usedScreenCaptureKit) " +
            "displays=\(result.snapshots.count) failure=\(result.failureMessage ?? "none")"
        )

        guard !result.snapshots.isEmpty else {
            isCapturing = false
            ScreenRecordingState.recordCapture(usable: false)
            if !preflightGranted && !result.usedScreenCaptureKit {
                // Legacy path: registers Capture in the Screen Recording list and shows the prompt.
                _ = CGRequestScreenCaptureAccess()
            }
            presentScreenRecordingAlert(
                preflightGranted: preflightGranted,
                permissionDenied: result.permissionDenied,
                detail: result.failureMessage
            )
            return
        }

        // A real frame proves Screen Recording works even if preflight was stale.
        ScreenRecordingState.recordCapture(usable: true)

        overlayController.start(snapshots: result.snapshots) { [weak self] snapshot, selection in
            self?.completeCapture(snapshot: snapshot, selection: selection)
        } onCancel: { [weak self] in
            self?.isCapturing = false
            DebugLog.log("Capture cancelled")
        }
    }

    private func completeCapture(snapshot: DisplaySnapshot, selection: CGRect) {
        defer { isCapturing = false }

        guard let cropped = ImageMath.crop(snapshot.image, selection: selection, viewSize: snapshot.screen.frame.size) else {
            presentCaptureFailure("The selected area was empty or could not be cropped.")
            return
        }
        guard let pngData = ImageUtils.pngData(from: cropped) else {
            presentCaptureFailure("The screenshot could not be encoded as PNG.")
            return
        }

        let capturedAt = Date()

        // Always copy to the clipboard.
        Clipboard.copy(image: cropped, pngData: pngData)

        // Save only when the user explicitly enabled auto-save.
        var savedURL: URL?
        var saveError: String?
        if Preferences.autoSaveEnabled {
            do {
                savedURL = try AutoSaver.save(pngData: pngData, date: capturedAt)
            } catch {
                saveError = error.localizedDescription
            }
        }

        let item = CaptureItem(
            id: UUID(),
            createdAt: capturedAt,
            pngData: pngData,
            pixelWidth: cropped.width,
            pixelHeight: cropped.height,
            savedURL: savedURL
        )
        store.add(item)

        NotificationManager.shared.notifyCapture(
            id: item.id,
            pngData: pngData,
            pixelWidth: cropped.width,
            pixelHeight: cropped.height,
            savedURL: savedURL,
            saveError: saveError
        )

        DebugLog.log(
            "Captured \(cropped.width)x\(cropped.height) px, png \(pngData.count) bytes, " +
            "saved=\(savedURL?.path ?? "no"), autoSave=\(Preferences.autoSaveEnabled)"
        )

        if let saveError {
            DispatchQueue.main.async { [weak self] in
                self?.presentAutoSaveFailure(saveError)
            }
        }
    }

    // MARK: - Preview and alerts

    private func openCapture(id: UUID, savedPath: String?) {
        if let item = store.item(withID: id) {
            previewController.show(item: item)
            return
        }
        if let savedPath, FileManager.default.fileExists(atPath: savedPath) {
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: savedPath)])
            return
        }
        presentMissingCaptureAlert()
    }

    @objc private func openRecentCapture(_ sender: NSMenuItem) {
        guard let idString = sender.representedObject as? String,
              let id = UUID(uuidString: idString),
              let item = store.item(withID: id) else {
            return
        }
        previewController.show(item: item)
    }

    @objc private func clearRecentCaptures() {
        store.removeAll()
    }

    @objc private func showPreferences() {
        preferencesController.show()
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }

    private func presentScreenRecordingAlert(preflightGranted: Bool, permissionDenied: Bool, detail: String?) {
        let alert = NSAlert()
        alert.alertStyle = .warning

        let needsPermission = !preflightGranted || permissionDenied
        let detailLine = detail.map { "\n\nDetails: \($0)" } ?? ""

        if !needsPermission {
            alert.messageText = "Capture could not read the screen"
            alert.informativeText = """
            Screen Recording is allowed, but macOS could not capture the display, so no screenshot was taken.\(detailLine)

            Quit Capture from the menu bar, reopen it, and try again. If it keeps happening, turn Capture off and on under System Settings → Privacy & Security → Screen Recording.
            """
            alert.addButton(withTitle: "OK")
            AppActivation.activate()
            alert.runModal()
            return
        }

        alert.messageText = "Screen Recording permission is needed"
        alert.informativeText = """
        Capture could not read your screen, so no screenshot was taken.\(detailLine)

        Open System Settings → Privacy & Security → Screen Recording and turn on Capture. If Capture is already listed and switched on (for example from an older copy of the app), remove it with −, add this copy with +, and turn it on. Then quit Capture from the menu bar and reopen it.

        Tip: rebuilding Capture gives it a new code signature, so macOS requires permission again after an update.
        """
        alert.addButton(withTitle: "Open System Settings")
        alert.addButton(withTitle: "Cancel")
        AppActivation.activate()
        if alert.runModal() == .alertFirstButtonReturn {
            SystemSettings.openScreenRecording()
        }
    }

    private func presentCaptureFailure(_ message: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Capture failed"
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        AppActivation.activate()
        alert.runModal()
    }

    private func presentAutoSaveFailure(_ message: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Screenshot copied, but auto-save failed"
        alert.informativeText = """
        \(message)

        The capture is still on the clipboard and in Recent Captures, so you can save it with Save As….
        """
        alert.addButton(withTitle: "OK")
        AppActivation.activate()
        alert.runModal()
    }

    private func presentMissingCaptureAlert() {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = "That capture is no longer available"
        alert.informativeText = "Recent captures are kept in memory only while Capture is running. If you saved the capture, open it from Finder."
        alert.addButton(withTitle: "OK")
        AppActivation.activate()
        alert.runModal()
    }
}

private extension KeyCombo {
    var menuModifierFlags: NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if modifiers & UInt32(cmdKey) != 0 { flags.insert(.command) }
        if modifiers & UInt32(shiftKey) != 0 { flags.insert(.shift) }
        if modifiers & UInt32(optionKey) != 0 { flags.insert(.option) }
        if modifiers & UInt32(controlKey) != 0 { flags.insert(.control) }
        return flags
    }
}

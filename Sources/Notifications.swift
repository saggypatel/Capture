import AppKit
import UserNotifications

/// Sends a system notification for every capture. When system notifications are unavailable
/// (denied, not determined, or delivery fails), an in-app banner is shown instead so there is
/// always a clickable notification that opens the capture.
final class NotificationManager: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationManager()

    enum Action {
        static let copy = "CAPTURE_ACTION_COPY"
        static let save = "CAPTURE_ACTION_SAVE"
        static let reveal = "CAPTURE_ACTION_REVEAL"
    }

    private static let categoryID = "CAPTURE_CAPTURED"
    private static let captureIDKey = "captureID"
    private static let savedPathKey = "savedPath"

    private(set) var authorizationStatus: UNAuthorizationStatus = .notDetermined
    private var didBootstrap = false

    var onOpenCapture: ((UUID, String?) -> Void)?
    var onCopyCapture: ((UUID) -> Void)?
    var onSaveCapture: ((UUID) -> Void)?
    var onRevealCapture: ((UUID, String?) -> Void)?

    var authorizationSummary: String {
        switch authorizationStatus {
        case .authorized, .provisional:
            return "Allowed"
        case .denied:
            return "Denied — in-app banners are used instead"
        case .notDetermined:
            return "Not requested yet"
        default:
            return "Unavailable — in-app banners are used instead"
        }
    }

    /// Call from applicationWillFinishLaunching so notification responses are delivered.
    func bootstrap() {
        guard !didBootstrap else { return }
        didBootstrap = true

        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.setNotificationCategories([makeCategory()])
        refreshSettings()
    }

    func requestAuthorizationIfNeeded() {
        UNUserNotificationCenter.current().getNotificationSettings { [weak self] settings in
            guard settings.authorizationStatus == .notDetermined else {
                self?.refreshSettings()
                return
            }
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, error in
                if let error {
                    DebugLog.log("Notification authorization error: \(error.localizedDescription)")
                }
                self?.refreshSettings()
            }
        }
    }

    func refreshSettings(completion: (() -> Void)? = nil) {
        UNUserNotificationCenter.current().getNotificationSettings { [weak self] settings in
            DispatchQueue.main.async {
                self?.authorizationStatus = settings.authorizationStatus
                NotificationCenter.default.post(name: .captureNotificationSettingsDidChange, object: nil)
                completion?()
            }
        }
    }

    /// Posts the system notification for a capture, falling back to an in-app banner.
    func notifyCapture(
        id: UUID,
        pngData: Data,
        pixelWidth: Int,
        pixelHeight: Int,
        savedURL: URL?,
        saveError: String?
    ) {
        let sizeText = "\(pixelWidth) × \(pixelHeight) px"
        let subtitle: String
        if let saveError {
            subtitle = "\(sizeText) • Copied to clipboard • Auto-save failed"
            DebugLog.log("Auto-save error: \(saveError)")
        } else if let savedURL {
            subtitle = "\(sizeText) • Copied and saved to \(savedURL.deletingLastPathComponent().lastPathComponent)"
        } else {
            subtitle = "\(sizeText) • Copied to clipboard"
        }
        let detail = "Click to preview, copy again, or save."

        UNUserNotificationCenter.current().getNotificationSettings { [weak self] settings in
            let authorized: Bool
            switch settings.authorizationStatus {
            case .authorized, .provisional:
                authorized = true
            default:
                authorized = false
            }
            let visibleSomewhere = settings.alertSetting == .enabled || settings.notificationCenterSetting == .enabled

            DispatchQueue.main.async {
                guard let self else { return }
                self.authorizationStatus = settings.authorizationStatus
                NotificationCenter.default.post(name: .captureNotificationSettingsDidChange, object: nil)

                guard authorized, visibleSomewhere else {
                    self.showFallback(id: id, pngData: pngData, subtitle: subtitle, detail: detail, savedPath: savedURL?.path)
                    return
                }

                let content = UNMutableNotificationContent()
                content.title = "Screenshot captured"
                if let saveError {
                    content.body = "\(sizeText) — copied to clipboard, but auto-save failed: \(saveError)"
                } else {
                    content.subtitle = subtitle
                    content.body = detail
                }
                content.sound = .default
                content.threadIdentifier = "captures"
                content.categoryIdentifier = Self.categoryID
                var userInfo: [String: Any] = [Self.captureIDKey: id.uuidString]
                if let savedURL { userInfo[Self.savedPathKey] = savedURL.path }
                content.userInfo = userInfo

                let request = UNNotificationRequest(
                    identifier: "capture-\(id.uuidString)",
                    content: content,
                    trigger: nil
                )
                UNUserNotificationCenter.current().add(request) { [weak self] error in
                    guard let error else { return }
                    DebugLog.log("Notification delivery failed: \(error.localizedDescription)")
                    DispatchQueue.main.async {
                        self?.showFallback(id: id, pngData: pngData, subtitle: subtitle, detail: detail, savedPath: savedURL?.path)
                    }
                }
            }
        }
    }

    private func makeCategory() -> UNNotificationCategory {
        let copy = UNNotificationAction(identifier: Action.copy, title: "Copy Again", options: [])
        let save = UNNotificationAction(identifier: Action.save, title: "Save As…", options: [])
        let reveal = UNNotificationAction(identifier: Action.reveal, title: "Reveal in Finder", options: [])
        return UNNotificationCategory(
            identifier: Self.categoryID,
            actions: [copy, save, reveal],
            intentIdentifiers: [],
            options: []
        )
    }

    private func showFallback(id: UUID, pngData: Data, subtitle: String, detail: String, savedPath: String?) {
        FallbackNotifier.shared.show(
            title: "Screenshot captured",
            subtitle: subtitle,
            detail: detail,
            pngData: pngData
        ) { [weak self] in
            guard let self else { return }
            if let open = self.onOpenCapture {
                open(id, savedPath)
            } else {
                AppActivation.activate()
                NotificationCenter.default.post(name: .captureNotificationClicked, object: nil, userInfo: ["captureID": id])
            }
        }
    }

    // MARK: - UNUserNotificationCenterDelegate

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        // Show banners even while Capture is the active app (for example, right after saving).
        completionHandler([.banner, .list, .sound])
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let userInfo = response.notification.request.content.userInfo
        let captureID = (userInfo[Self.captureIDKey] as? String).flatMap(UUID.init(uuidString:))
        let savedPath = userInfo[Self.savedPathKey] as? String

        DispatchQueue.main.async { [weak self] in
            guard let self else {
                completionHandler()
                return
            }
            switch response.actionIdentifier {
            case UNNotificationDefaultActionIdentifier:
                if let captureID {
                    self.onOpenCapture?(captureID, savedPath)
                }
            case Action.copy:
                if let captureID { self.onCopyCapture?(captureID) }
            case Action.save:
                if let captureID { self.onSaveCapture?(captureID) }
            case Action.reveal:
                if let captureID, let savedPath, FileManager.default.fileExists(atPath: savedPath) {
                    self.onRevealCapture?(captureID, savedPath)
                } else if let captureID {
                    // Nothing on disk yet (auto-save is off): offer to save it now.
                    self.onSaveCapture?(captureID)
                }
            default:
                break
            }
            completionHandler()
        }
    }
}

extension Notification.Name {
    static let captureNotificationClicked = Notification.Name("CaptureNotificationClicked")
}

enum AppActivation {
    static func activate() {
        // Menu bar agents have no Dock icon, so explicitly bring the app forward when a
        // preview, save panel, or alert needs focus.
        NSApp.activate(ignoringOtherApps: true)
    }
}

import AppKit
import CoreGraphics
import ScreenCaptureKit

struct DisplaySnapshot {
    let displayID: CGDirectDisplayID
    let screen: NSScreen
    let image: CGImage
}

struct DisplaySnapshotResult {
    let snapshots: [DisplaySnapshot]
    let failureMessage: String?
    let permissionDenied: Bool
    let usedScreenCaptureKit: Bool
}

enum ScreenCapture {
    /// Freezes every display up front so the overlay can be drawn on top without the
    /// capture ever including the dimming layer, selection border, or cursor.
    ///
    /// macOS 14+ uses ScreenCaptureKit: `CGDisplayCreateImage` can return a flat gray
    /// placeholder on newer macOS releases even when Screen Recording is granted.
    /// The completion handler is always called on the main queue.
    static func snapshotDisplays(
        preflightGranted: Bool,
        completion: @escaping (DisplaySnapshotResult) -> Void
    ) {
        if #available(macOS 14.0, *) {
            snapshotWithScreenCaptureKit(preflightGranted: preflightGranted, completion: completion)
        } else {
            let snapshots = legacySnapshots()
            let result = DisplaySnapshotResult(
                snapshots: snapshots,
                failureMessage: snapshots.isEmpty ? "No display frame could be captured with Core Graphics." : nil,
                permissionDenied: !preflightGranted,
                usedScreenCaptureKit: false
            )
            DispatchQueue.main.async { completion(result) }
        }
    }

    // MARK: - ScreenCaptureKit (macOS 14+)

    @available(macOS 14.0, *)
    private static func snapshotWithScreenCaptureKit(
        preflightGranted: Bool,
        completion: @escaping (DisplaySnapshotResult) -> Void
    ) {
        SCShareableContent.getExcludingDesktopWindows(true, onScreenWindowsOnly: true) { content, error in
            guard let content else {
                let message = describe(error) ?? "ScreenCaptureKit returned no shareable content."
                DebugLog.log("SCShareableContent failed: \(message)")
                finishCaptureKit(
                    snapshots: legacySnapshots(),
                    failureMessage: message,
                    permissionDenied: isPermissionError(error) || !preflightGranted,
                    completion: completion
                )
                return
            }

            let screens = NSScreen.screens

            let pairs: [(screen: NSScreen, display: SCDisplay)] = screens.compactMap { screen in
                guard let displayID = displayID(for: screen),
                      let display = content.displays.first(where: { $0.displayID == displayID }) else {
                    DebugLog.log("No SCDisplay for screen \(screen.frame)")
                    return nil
                }
                return (screen, display)
            }

            guard !pairs.isEmpty else {
                let message = "ScreenCaptureKit found no matching displays for the active screens."
                DebugLog.log(message)
                finishCaptureKit(
                    snapshots: legacySnapshots(),
                    failureMessage: message,
                    permissionDenied: !preflightGranted,
                    completion: completion
                )
                return
            }

            let lock = NSLock()
            var captured: [Int: DisplaySnapshot] = [:]
            var failures: [(index: Int, message: String, permissionDenied: Bool)] = []
            let group = DispatchGroup()

            for (index, pair) in pairs.enumerated() {
                let filter = SCContentFilter(
                    display: pair.display,
                    excludingWindows: []
                )
                let configuration = SCStreamConfiguration()
                let scale = CGFloat(filter.pointPixelScale)
                let contentRect = filter.contentRect
                let pixelWidth = Int((contentRect.width * scale).rounded())
                let pixelHeight = Int((contentRect.height * scale).rounded())
                let fallbackWidth = CGDisplayPixelsWide(pair.display.displayID)
                let fallbackHeight = CGDisplayPixelsHigh(pair.display.displayID)
                let width = pixelWidth > 0 ? pixelWidth : fallbackWidth
                let height = pixelHeight > 0 ? pixelHeight : fallbackHeight
                configuration.width = width
                configuration.height = height
                configuration.showsCursor = false
                configuration.capturesAudio = false
                configuration.scalesToFit = true
                configuration.preservesAspectRatio = true
                configuration.captureResolution = .best

                DebugLog.log(
                    "SCK capture display \(pair.display.displayID) screen=\(Int(pair.screen.frame.width))x\(Int(pair.screen.frame.height)) " +
                    "contentRect=\(Int(contentRect.width))x\(Int(contentRect.height)) scale=\(scale) " +
                    "request=\(width)x\(height) desktopIncluded=true"
                )

                group.enter()
                SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration) { image, error in
                    defer { group.leave() }
                    if let image {
                        DebugLog.log("SCK image display \(pair.display.displayID) \(image.width)x\(image.height)")
                        lock.lock()
                        captured[index] = DisplaySnapshot(displayID: pair.display.displayID, screen: pair.screen, image: image)
                        lock.unlock()
                    } else {
                        let message = describe(error) ?? "unknown ScreenCaptureKit error"
                        DebugLog.log("SCK capture failed for display \(pair.display.displayID): \(message)")
                        lock.lock()
                        failures.append((index, message, isPermissionError(error)))
                        lock.unlock()
                    }
                }
            }

            group.notify(queue: .global(qos: .userInitiated)) {
                lock.lock()
                let capturedCopy = captured
                let failuresCopy = failures
                lock.unlock()

                var snapshots: [DisplaySnapshot] = []
                var failureMessages: [String] = []
                for index in pairs.indices {
                    if let snapshot = capturedCopy[index] {
                        snapshots.append(snapshot)
                    } else if let legacy = legacySnapshot(for: pairs[index].screen, displayID: pairs[index].display.displayID) {
                        snapshots.append(legacy)
                    } else if let failure = failuresCopy.first(where: { $0.index == index }) {
                        failureMessages.append(failure.message)
                    } else {
                        failureMessages.append("display \(pairs[index].display.displayID) returned no image")
                    }
                }

                let capturePermissionDenied = failuresCopy.contains { $0.permissionDenied }
                finishCaptureKit(
                    snapshots: snapshots,
                    failureMessage: failureMessages.isEmpty ? nil : failureMessages.joined(separator: "; "),
                    permissionDenied: !preflightGranted || capturePermissionDenied,
                    completion: completion
                )
            }
        }
    }

    @available(macOS 14.0, *)
    private static func finishCaptureKit(
        snapshots: [DisplaySnapshot],
        failureMessage: String?,
        permissionDenied: Bool,
        completion: @escaping (DisplaySnapshotResult) -> Void
    ) {
        let result = DisplaySnapshotResult(
            snapshots: snapshots,
            failureMessage: snapshots.isEmpty ? failureMessage : nil,
            permissionDenied: snapshots.isEmpty ? permissionDenied : false,
            usedScreenCaptureKit: true
        )
        DispatchQueue.main.async { completion(result) }
    }

    // MARK: - Legacy Core Graphics fallback

    private static func legacySnapshots() -> [DisplaySnapshot] {
        var snapshots: [DisplaySnapshot] = []
        for screen in NSScreen.screens {
            guard let id = displayID(for: screen) else { continue }
            if let snapshot = legacySnapshot(for: screen, displayID: id) {
                snapshots.append(snapshot)
            }
        }
        return snapshots
    }

    private static func legacySnapshot(for screen: NSScreen, displayID: CGDirectDisplayID) -> DisplaySnapshot? {
        guard let image = CGDisplayCreateImage(displayID) else {
            DebugLog.log("CGDisplayCreateImage returned nil for display \(displayID)")
            return nil
        }
        // On recent macOS a blocked capture is a flat gray frame, not nil. Never hand
        // that placeholder to the overlay.
        if image.isUniformColor {
            DebugLog.log("Ignoring uniform (placeholder) frame from CGDisplayCreateImage for display \(displayID)")
            return nil
        }
        return DisplaySnapshot(displayID: displayID, screen: screen, image: image)
    }

    private static func displayID(for screen: NSScreen) -> CGDirectDisplayID? {
        guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
            return nil
        }
        return CGDirectDisplayID(number.uint32Value)
    }

    private static func describe(_ error: Error?) -> String? {
        guard let error else { return nil }
        let ns = error as NSError
        return "\(ns.localizedDescription) (domain \(ns.domain), code \(ns.code))"
    }

    /// SCStreamErrorCode.userDeclined (-3801), compared numerically so it does not depend
    /// on how the Objective-C error enum is imported into Swift.
    private static func isPermissionError(_ error: Error?) -> Bool {
        guard let error else { return false }
        let ns = error as NSError
        return ns.domain == "SCStreamErrorDomain" && ns.code == -3801
    }
}

extension Notification.Name {
    static let captureScreenRecordingStateDidChange = Notification.Name("CaptureScreenRecordingStateDidChange")
}

/// Tracks whether a real (non-placeholder) frame has been captured in this run.
/// `CGPreflightScreenCaptureAccess()` is normally authoritative, but immediately after an
/// update (or on some OS builds) it can lag behind the TCC decision. A capture that yields a
/// real frame is proof that Screen Recording works, so the UI can reflect that.
enum ScreenRecordingState {
    private(set) static var captureVerifiedWorking = false

    static var preflightGranted: Bool {
        CGPreflightScreenCaptureAccess()
    }

    static var isUsable: Bool {
        preflightGranted || captureVerifiedWorking
    }

    static func recordCapture(usable: Bool) {
        guard captureVerifiedWorking != usable else { return }
        captureVerifiedWorking = usable
        if Thread.isMainThread {
            NotificationCenter.default.post(name: .captureScreenRecordingStateDidChange, object: nil)
        } else {
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: .captureScreenRecordingStateDidChange, object: nil)
            }
        }
    }
}

extension CGImage {
    /// Downsamples to a tiny bitmap and checks whether every pixel is identical.
    ///
    /// On recent macOS, `CGDisplayCreateImage` without Screen Recording permission does not
    /// return nil; it returns a flat gray frame. This check is only used when preflight reports
    /// no permission, to distinguish that placeholder from a frame that actually works.
    var isUniformColor: Bool {
        let side = 24
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        return pixels.withUnsafeMutableBytes { raw -> Bool in
            guard let base = raw.baseAddress,
                  let context = CGContext(
                    data: base,
                    width: side,
                    height: side,
                    bitsPerComponent: 8,
                    bytesPerRow: side * 4,
                    space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
                  ) else {
                return false
            }
            context.interpolationQuality = .high
            context.draw(self, in: CGRect(x: 0, y: 0, width: side, height: side))

            let bytes = base.assumingMemoryBound(to: UInt8.self)
            let r = bytes[0], g = bytes[1], b = bytes[2], a = bytes[3]
            var index = 4
            while index < raw.count {
                if bytes[index] != r || bytes[index + 1] != g || bytes[index + 2] != b || bytes[index + 3] != a {
                    return false
                }
                index += 4
            }
            return true
        }
    }
}

enum SystemSettings {
    static func openScreenRecording() {
        open(
            "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture",
            fallback: "x-apple.systempreferences:com.apple.preference.security"
        )
    }

    static func openNotifications() {
        open(
            "x-apple.systempreferences:com.apple.Notifications-Settings.extension",
            fallback: "x-apple.systempreferences:com.apple.preference.notifications"
        )
    }

    private static func open(_ primary: String, fallback: String) {
        if let url = URL(string: primary), NSWorkspace.shared.open(url) {
            return
        }
        if let url = URL(string: fallback) {
            NSWorkspace.shared.open(url)
        }
    }
}

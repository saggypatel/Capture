import AppKit
import CoreGraphics
import Foundation
import UniformTypeIdentifiers

// MARK: - Capture model

struct CaptureItem {
    let id: UUID
    let createdAt: Date
    let pngData: Data
    let pixelWidth: Int
    let pixelHeight: Int
    var savedURL: URL?

    var pixelSizeText: String { "\(pixelWidth) × \(pixelHeight)" }

    func withSavedURL(_ url: URL?) -> CaptureItem {
        var copy = self
        copy.savedURL = url
        return copy
    }
}

// MARK: - Notifications

extension Notification.Name {
    static let capturePreferencesDidChange = Notification.Name("CapturePreferencesDidChange")
    static let captureStoreDidChange = Notification.Name("CaptureStoreDidChange")
    static let captureNotificationSettingsDidChange = Notification.Name("CaptureNotificationSettingsDidChange")
}

// MARK: - Preferences

enum Preferences {
    static let autoSaveKey = "autoSaveEnabled"
    static let saveFolderKey = "saveFolderPath"
    static let firstLaunchShownKey = "firstLaunchShown"

    static var autoSaveEnabled: Bool {
        get { UserDefaults.standard.bool(forKey: autoSaveKey) }
        set {
            UserDefaults.standard.set(newValue, forKey: autoSaveKey)
            NotificationCenter.default.post(name: .capturePreferencesDidChange, object: nil)
        }
    }

    static var saveDirectoryURL: URL {
        if let path = UserDefaults.standard.string(forKey: saveFolderKey), !path.isEmpty {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        return defaultSaveDirectoryURL
    }

    static var defaultSaveDirectoryURL: URL {
        let pictures = FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser
        return pictures.appendingPathComponent("Capture", isDirectory: true)
    }

    static func setSaveDirectory(_ url: URL) {
        UserDefaults.standard.set(url.path, forKey: saveFolderKey)
        NotificationCenter.default.post(name: .capturePreferencesDidChange, object: nil)
    }

    static func resetSaveDirectory() {
        UserDefaults.standard.removeObject(forKey: saveFolderKey)
        NotificationCenter.default.post(name: .capturePreferencesDidChange, object: nil)
    }

    static var usesCustomSaveDirectory: Bool {
        guard let path = UserDefaults.standard.string(forKey: saveFolderKey) else { return false }
        return !path.isEmpty
    }

    static func abbreviatedPath(_ url: URL) -> String {
        (url.path as NSString).abbreviatingWithTildeInPath
    }
}

// MARK: - Recent captures (in-memory only)

final class CaptureStore {
    static let shared = CaptureStore()

    private(set) var items: [CaptureItem] = []
    var onChange: (() -> Void)?
    private let maxItems = 8
    private let maxTotalBytes = 64 * 1024 * 1024

    private init() {}

    func add(_ item: CaptureItem) {
        items.insert(item, at: 0)
        trim()
        onChange?()
        NotificationCenter.default.post(name: .captureStoreDidChange, object: nil)
    }

    func item(withID id: UUID) -> CaptureItem? {
        items.first { $0.id == id }
    }

    func markSaved(id: UUID, url: URL) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].savedURL = url
        onChange?()
    }

    func removeAll() {
        guard !items.isEmpty else { return }
        items.removeAll()
        onChange?()
        NotificationCenter.default.post(name: .captureStoreDidChange, object: nil)
    }

    private func trim() {
        if items.count > maxItems {
            items.removeLast(items.count - maxItems)
        }
        var total = items.reduce(0) { $0 + $1.pngData.count }
        while total > maxTotalBytes, items.count > 1 {
            total -= items.removeLast().pngData.count
        }
    }
}

// MARK: - Names and dates

enum CaptureNaming {
    private static let baseFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        return formatter
    }()

    static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()

    static func baseName(for date: Date) -> String {
        "Capture \(baseFormatter.string(from: date))"
    }

    static func fileName(for date: Date) -> String {
        baseName(for: date) + ".png"
    }

    static func uniqueURL(in directory: URL, baseName: String, fileExtension: String = "png") -> URL {
        var candidate = directory.appendingPathComponent("\(baseName).\(fileExtension)")
        var counter = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = directory.appendingPathComponent("\(baseName) \(counter).\(fileExtension)")
            counter += 1
        }
        return candidate
    }
}

// MARK: - Geometry

enum ImageMath {
    static let minimumSelectionPoints: CGFloat = 2.0

    /// Converts a selection rectangle expressed in view points (origin bottom-left) into
    /// an integral pixel rectangle in CGImage coordinates (origin top-left).
    static func pixelRect(for selection: CGRect, in viewBounds: CGRect, imageWidth: Int, imageHeight: Int) -> CGRect {
        guard imageWidth > 0, imageHeight > 0, viewBounds.width > 0, viewBounds.height > 0 else { return .zero }

        let bounds = CGRect(origin: .zero, size: viewBounds.size)
        let clipped = selection.standardized.intersection(bounds)
        guard !clipped.isNull, clipped.width > 0, clipped.height > 0 else { return .zero }

        let scaleX = CGFloat(imageWidth) / bounds.width
        let scaleY = CGFloat(imageHeight) / bounds.height

        let left = max(0, min(CGFloat(imageWidth), (clipped.minX * scaleX).rounded()))
        let right = max(0, min(CGFloat(imageWidth), (clipped.maxX * scaleX).rounded()))
        let top = max(0, min(CGFloat(imageHeight), ((bounds.height - clipped.maxY) * scaleY).rounded()))
        let bottom = max(0, min(CGFloat(imageHeight), ((bounds.height - clipped.minY) * scaleY).rounded()))

        let width = right - left
        let height = bottom - top
        guard width >= 1, height >= 1 else { return .zero }
        return CGRect(x: left, y: top, width: width, height: height)
    }

    static func pixelSize(for selection: CGRect, in viewBounds: CGRect, imageWidth: Int, imageHeight: Int) -> (width: Int, height: Int) {
        let rect = pixelRect(for: selection, in: viewBounds, imageWidth: imageWidth, imageHeight: imageHeight)
        return (Int(rect.width), Int(rect.height))
    }

    static func crop(_ image: CGImage, selection: CGRect, viewSize: CGSize) -> CGImage? {
        let rect = pixelRect(
            for: selection,
            in: CGRect(origin: .zero, size: viewSize),
            imageWidth: image.width,
            imageHeight: image.height
        )
        guard rect.width >= 1, rect.height >= 1 else { return nil }
        return image.cropping(to: rect)
    }
}

// MARK: - Image encoding

enum ImageUtils {
    static func pngData(from image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data as CFMutableData, UTType.png.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }

    static func tiffData(from image: CGImage) -> Data? {
        NSBitmapImageRep(cgImage: image).representation(using: .tiff, properties: [:])
    }

    static func cgImage(from pngData: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(pngData as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }
}

// MARK: - Clipboard

enum Clipboard {
    /// Copies the image as both TIFF (legacy / native) and PNG so every receiving app can paste it.
    @discardableResult
    static func copy(image: CGImage, pngData: Data) -> Bool {
        let tiff = ImageUtils.tiffData(from: image)
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        var copied = false
        if let tiff, pasteboard.setData(tiff, forType: .tiff) {
            copied = true
        }
        if pasteboard.setData(pngData, forType: .png) {
            copied = true
        }
        return copied
    }

    @discardableResult
    static func copy(pngData: Data) -> Bool {
        guard let image = ImageUtils.cgImage(from: pngData) else { return false }
        return copy(image: image, pngData: pngData)
    }
}

// MARK: - Saving

enum CaptureSaveError: LocalizedError {
    case writeFailed(String)

    var errorDescription: String? {
        switch self {
        case .writeFailed(let message):
            return message
        }
    }
}

enum AutoSaver {
    @discardableResult
    static func save(pngData: Data, date: Date, to directory: URL? = nil) throws -> URL {
        let folder = directory ?? Preferences.saveDirectoryURL
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            throw CaptureSaveError.writeFailed("Could not create \(Preferences.abbreviatedPath(folder)): \(error.localizedDescription)")
        }

        let url = CaptureNaming.uniqueURL(in: folder, baseName: CaptureNaming.baseName(for: date))
        do {
            try pngData.write(to: url, options: .atomic)
        } catch {
            throw CaptureSaveError.writeFailed("Could not write \(url.lastPathComponent): \(error.localizedDescription)")
        }
        return url
    }
}

// MARK: - Logging

enum DebugLog {
    private static let enabled = ProcessInfo.processInfo.environment["CAPTURE_DEBUG"] == "1"

    static func log(_ message: @autoclosure () -> String) {
        guard enabled else { return }
        FileHandle.standardError.write(Data(("[Capture] " + message() + "\n").utf8))
    }
}

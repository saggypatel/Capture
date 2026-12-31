import CoreGraphics
import Foundation
import Vision

/// Sensitive text classes recognized locally by Privacy Pass.
enum PrivacyCategory: String, CaseIterable, Hashable {
    case email
    case phoneNumber
    case paymentCard
    case credential
    case sensitiveURL

    var title: String {
        switch self {
        case .email: "Email address"
        case .phoneNumber: "Phone number"
        case .paymentCard: "Possible payment card"
        case .credential: "Credential or API token"
        case .sensitiveURL: "URL with sensitive parameter"
        }
    }
}

/// A candidate region in normalized image coordinates (Vision's bottom-left origin).
/// Sensitive OCR text is deliberately not retained or exposed to the UI.
struct PrivacyFinding: Identifiable {
    let id: UUID
    let bounds: CGRect
    let categories: Set<PrivacyCategory>
    let confidence: Float

    init(id: UUID = UUID(), bounds: CGRect, categories: Set<PrivacyCategory>, confidence: Float) {
        self.id = id
        self.bounds = bounds
        self.categories = categories
        self.confidence = confidence
    }

    var title: String {
        PrivacyCategory.allCases.filter(categories.contains).map(\.title).joined(separator: " · ")
    }
}

enum PrivacyScanner {
    private static let emailRegex = try! NSRegularExpression(
        pattern: #"(?i)[A-Z0-9._%+\-]+@[A-Z0-9.\-]+\.[A-Z]{2,}"#
    )
    private static let phoneRegex = try! NSRegularExpression(
        pattern: #"(?<![A-Z0-9])\+?\d[\d\s().\-]{5,}\d(?![A-Z0-9])"#,
        options: [.caseInsensitive]
    )
    private static let cardRegex = try! NSRegularExpression(
        pattern: #"(?<!\d)(?:\d[ -]?){12,18}\d(?!\d)"#
    )
    private static let credentialRegex = try! NSRegularExpression(
        pattern: #"(?i)\b(?:sk-[A-Z0-9_\-]{16,}|gh[pousr]_[A-Z0-9_]{20,}|github_pat_[A-Z0-9_]{20,}|AKIA[0-9A-Z]{16}|xox[baprs]-[A-Z0-9-]{10,}|eyJ[A-Z0-9_\-]{8,}\.[A-Z0-9_\-]{8,}\.[A-Z0-9_\-]{8,})\b"#
    )
    private static let keyValueRegex = try! NSRegularExpression(
        pattern: #"(?i)\b(?:[A-Z0-9]+[_-])*(?:api[_ -]?key|access[_ -]?token|refresh[_ -]?token|client[_ -]?secret|secret(?:[_ -]access)?[_ -]?key|password|passwd|secret|token)\b\s*[:=]\s*[^\s,;]{6,}"#
    )
    private static let urlRegex = try! NSRegularExpression(
        pattern: #"(?i)https?://[^\s<>\"'()]+"#
    )
    private static let sensitiveQueryNames: Set<String> = [
        "token", "access_token", "refresh_token", "api_key", "apikey", "key",
        "secret", "password", "passwd", "auth", "authorization", "session", "code",
    ]

    /// Performs OCR with Vision and returns only lines matching a sensitive-data rule.
    /// Vision runs locally; no image or recognized text is sent over the network.
    static func scan(_ image: CGImage) throws -> [PrivacyFinding] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        try handler.perform([request])

        let imageBounds = CGRect(x: 0, y: 0, width: 1, height: 1)
        return (request.results ?? []).compactMap { observation in
            guard let candidate = observation.topCandidates(1).first else { return nil }
            let categories = detectSensitiveCategories(in: candidate.string)
            guard !categories.isEmpty else { return nil }

            // A little margin helps cover antialiased glyph edges and OCR box variation.
            let box = observation.boundingBox
            let padded = box.insetBy(dx: -max(0.006, box.width * 0.035),
                                     dy: -max(0.009, box.height * 0.16))
                .intersection(imageBounds)
            guard !padded.isNull, padded.width > 0, padded.height > 0 else { return nil }
            return PrivacyFinding(bounds: padded, categories: categories, confidence: candidate.confidence)
        }
    }

    /// Pure text detector used by the OCR scanner and deterministic tests.
    static func detectSensitiveCategories(in text: String) -> Set<PrivacyCategory> {
        var categories = Set<PrivacyCategory>()
        let range = NSRange(text.startIndex..., in: text)

        if emailRegex.firstMatch(in: text, range: range) != nil {
            categories.insert(.email)
        }

        let cardMatches = cardRegex.matches(in: text, range: range)
        let hasValidCard = cardMatches.contains { match in
            guard let swiftRange = Range(match.range, in: text) else { return false }
            return passesLuhn(String(text[swiftRange]))
        }
        if hasValidCard { categories.insert(.paymentCard) }

        if credentialRegex.firstMatch(in: text, range: range) != nil
            || keyValueRegex.firstMatch(in: text, range: range) != nil {
            categories.insert(.credential)
        }

        if containsSensitiveURL(in: text, range: range) {
            categories.insert(.sensitiveURL)
        }

        if !hasValidCard, containsPhoneNumber(in: text, range: range) {
            categories.insert(.phoneNumber)
        }
        return categories
    }

    private static func containsPhoneNumber(in text: String, range: NSRange) -> Bool {
        for match in phoneRegex.matches(in: text, range: range) {
            guard let swiftRange = Range(match.range, in: text) else { continue }
            let value = String(text[swiftRange])
            let digits = value.filter(\.isNumber).count
            let hasPhoneFormatting = value.contains(where: { "+-(). ".contains($0) })
            if (9...15).contains(digits), hasPhoneFormatting { return true }
        }
        return false
    }

    private static func containsSensitiveURL(in text: String, range: NSRange) -> Bool {
        for match in urlRegex.matches(in: text, range: range) {
            guard let swiftRange = Range(match.range, in: text) else { continue }
            let value = String(text[swiftRange]).trimmingCharacters(in: CharacterSet(charactersIn: ".,;:!?]"))
            guard let components = URLComponents(string: value) else { continue }
            if components.user != nil || components.password != nil { return true }
            if components.queryItems?.contains(where: {
                sensitiveQueryNames.contains($0.name.lowercased()) && !($0.value ?? "").isEmpty
            }) == true {
                return true
            }
        }
        return false
    }

    private static func passesLuhn(_ value: String) -> Bool {
        let digits = value.filter(\.isNumber).compactMap(\.wholeNumberValue)
        guard (13...19).contains(digits.count) else { return false }
        let sum = digits.reversed().enumerated().reduce(0) { total, pair in
            let (index, digit) = pair
            if index.isMultiple(of: 2) { return total + digit }
            let doubled = digit * 2
            return total + (doubled > 9 ? doubled - 9 : doubled)
        }
        return sum.isMultiple(of: 10)
    }
}

/// Bakes review-approved privacy masks into new image pixels. The source CGImage is never
/// mutated; a fresh flattened image is returned with opaque black rectangles.
enum PrivacyRedactor {
    static func apply(_ findings: [PrivacyFinding], to image: CGImage) -> CGImage? {
        let width = image.width
        let height = image.height
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        guard let context = CGContext(data: nil, width: width, height: height,
                                      bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.draw(image, in: bounds)
        context.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        for finding in findings {
            let normalized = finding.bounds.standardized.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
            guard !normalized.isNull, normalized.width > 0, normalized.height > 0 else { continue }
            let pixelRect = CGRect(x: normalized.minX * CGFloat(width),
                                   y: normalized.minY * CGFloat(height),
                                   width: normalized.width * CGFloat(width),
                                   height: normalized.height * CGFloat(height)).integral.intersection(bounds)
            if pixelRect.width > 0, pixelRect.height > 0 { context.fill(pixelRect) }
        }
        return context.makeImage()
    }
}

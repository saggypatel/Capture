import CoreGraphics
import CoreText
import Foundation

@main
struct PrivacyPassTests {
    static func main() throws {
        testTextDetectionRules()
        try testOnDeviceOCRAndOpaqueRedaction()
        print("All Privacy Pass tests passed.")
    }

    private static func testTextDetectionRules() {
        expect(PrivacyScanner.detectSensitiveCategories(in: "Contact alice@example.com").contains(.email),
               "detects email addresses")
        expect(PrivacyScanner.detectSensitiveCategories(in: "Call +1 (415) 555-2671").contains(.phoneNumber),
               "detects formatted phone numbers")
        expect(PrivacyScanner.detectSensitiveCategories(in: "Card 4111 1111 1111 1111").contains(.paymentCard),
               "detects Luhn-valid payment card numbers")
        expect(!PrivacyScanner.detectSensitiveCategories(in: "Card 4111 1111 1111 1112").contains(.paymentCard),
               "does not flag an invalid Luhn card number")
        expect(PrivacyScanner.detectSensitiveCategories(in: "API_KEY=sk-1234567890abcdefghijklmnop").contains(.credential),
               "detects credential assignments")
        expect(PrivacyScanner.detectSensitiveCategories(in: "AWS_SECRET_ACCESS_KEY=not-a-real-secret-value").contains(.credential),
               "detects cloud-provider secret assignments")
        expect(PrivacyScanner.detectSensitiveCategories(in: "https://example.test/callback?access_token=abc123").contains(.sensitiveURL),
               "detects URLs with sensitive query parameters")
        expect(PrivacyScanner.detectSensitiveCategories(in: "Release 12.4.1").isEmpty,
               "does not flag ordinary version strings")
    }

    private static func testOnDeviceOCRAndOpaqueRedaction() throws {
        guard let image = makeSyntheticImage() else { fatalError("Could not create synthetic OCR fixture") }
        let findings = try PrivacyScanner.scan(image)
        expect(findings.contains { $0.categories.contains(.email) }, "Vision OCR finds email text in a local image")
        expect(findings.contains { $0.categories.contains(.phoneNumber) }, "Vision OCR finds phone text in a local image")

        guard let redacted = PrivacyRedactor.apply(findings, to: image) else {
            fatalError("Could not apply privacy redactions")
        }
        let opaqueMaskCount = findings.filter { finding in
            let x = min(image.width - 1, max(0, Int(finding.bounds.midX * CGFloat(image.width))))
            let y = min(image.height - 1, max(0, Int(finding.bounds.midY * CGFloat(image.height))))
            return pixel(redacted, x: x, y: y).map { $0.0 < 8 && $0.1 < 8 && $0.2 < 8 } ?? false
        }.count
        expect(opaqueMaskCount == findings.count, "selected findings are covered by opaque black pixels")

        let remaining = try PrivacyScanner.scan(redacted)
        expect(remaining.isEmpty, "a fresh OCR scan finds no fixture secrets after flattening redactions")
    }

    private static func makeSyntheticImage() -> CGImage? {
        let width = 1500
        let height = 360
        guard let context = CGContext(data: nil, width: width, height: height,
                                      bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))

        draw("alice@example.com", at: CGPoint(x: 60, y: 220), size: 58, in: context)
        draw("+1 (415) 555-2671", at: CGPoint(x: 60, y: 90), size: 58, in: context)
        return context.makeImage()
    }

    private static func draw(_ text: String, at point: CGPoint, size: CGFloat, in context: CGContext) {
        let font = CTFontCreateWithName("Helvetica" as CFString, size, nil)
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0, alpha: 1),
        ]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
        context.textPosition = point
        CTLineDraw(line, context)
    }

    private static func pixel(_ image: CGImage, x: Int, y: Int) -> (UInt8, UInt8, UInt8)? {
        var bytes = [UInt8](repeating: 0, count: 4)
        guard let context = CGContext(data: &bytes, width: 1, height: 1,
                                      bitsPerComponent: 8, bytesPerRow: 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.draw(image, in: CGRect(x: -x, y: -y, width: image.width, height: image.height))
        return (bytes[0], bytes[1], bytes[2])
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        guard condition() else {
            fputs("FAIL: \(message)\n", stderr)
            exit(1)
        }
        print("PASS: \(message)")
    }
}

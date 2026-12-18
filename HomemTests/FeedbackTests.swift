import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import Homem

final class FeedbackTests: XCTestCase {
    func testFeedbackNeedsTextOrAnImage() throws {
        let blank = " \t\n\u{3000}"
        XCTAssertFalse(FeedbackClient.canSend(message: "", images: []))
        XCTAssertFalse(FeedbackClient.canSend(message: blank, images: []))
        XCTAssertTrue(FeedbackClient.canSend(message: "Test", images: []))
        let jpeg = try syntheticJPEG()
        XCTAssertTrue(FeedbackClient.canSend(message: "", images: [jpeg]))
        XCTAssertTrue(FeedbackClient.canSend(message: blank, images: [jpeg]))
    }

    func testMessageLimitCountsUTF16CodeUnits() {
        let limit = String(repeating: "😀", count: 2_000)
        XCTAssertTrue(FeedbackClient.canSend(message: limit, images: []))
        XCTAssertFalse(FeedbackClient.canSend(message: limit + "a", images: []))
    }

    func testAttachmentLimitsApplyToEveryImage() {
        let maxBytes = 8 * 1_024 * 1_024
        let image = Data(count: maxBytes)
        let four = Array(repeating: image, count: 4)
        XCTAssertTrue(FeedbackClient.canSend(message: "", images: four))
        XCTAssertFalse(FeedbackClient.canSend(message: "Test", images: four + [image]))
        XCTAssertFalse(FeedbackClient.canSend(message: "Test", images: [image, Data()]))
        XCTAssertFalse(FeedbackClient.canSend(message: "Test", images: [image, Data(count: maxBytes + 1)]))
    }

    @MainActor func testInvalidFeedbackCannotBeEncoded() {
        XCTAssertThrowsError(try FeedbackClient.body(message: " \n", images: []))
        XCTAssertThrowsError(try FeedbackClient.body(message: String(repeating: "a", count: 4_001), images: []))
        XCTAssertThrowsError(try FeedbackClient.body(message: "Test", images: [Data()]))
    }

    @MainActor func testBodyContainsOnlyFeedbackAndAllowedMetadata() throws {
        let jpeg = try syntheticJPEG()
        let message = "Fixture\nテスト"
        let data = try FeedbackClient.body(message: message, images: [jpeg])
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let metadata: Set<String> = ["appVersion", "appBuild", "deviceModel", "osVersion", "locale"]
        XCTAssertEqual(Set(body.keys), metadata.union(["message", "images"]))
        for key in metadata { XCTAssertTrue(body[key] is String, key) }
        XCTAssertEqual(body["message"] as? String, message)
        let images = try XCTUnwrap(body["images"] as? [[String: String]])
        XCTAssertEqual(images, [["data": jpeg.base64EncodedString(), "mediaType": "image/jpeg"]])
    }

    func testInvalidImagesAreRejected() {
        XCTAssertNil(FeedbackClient.jpegData(Data()))
        XCTAssertNil(FeedbackClient.jpegData(Data("not an image".utf8)))
    }

    func testJPEGDownsamplingRemovesLocationAndCaptureTime() throws {
        let gps: [CFString: Any] = [kCGImagePropertyGPSLatitude: 1.0, kCGImagePropertyGPSLatitudeRef: "N",
                                    kCGImagePropertyGPSLongitude: 2.0, kCGImagePropertyGPSLongitudeRef: "E"]
        let timestamp = "2001:02:03 04:05:06"
        let input = try syntheticJPEG(width: 3_072, properties: [
            kCGImagePropertyGPSDictionary: gps,
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: timestamp]
        ])
        let source = try XCTUnwrap(CGImageSourceCreateWithData(input as CFData, nil))
        let before = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        let originalExif = try XCTUnwrap(before[kCGImagePropertyExifDictionary] as? [CFString: Any])
        XCTAssertEqual(originalExif[kCGImagePropertyExifDateTimeOriginal] as? String, timestamp)
        let originalGPS = try XCTUnwrap(before[kCGImagePropertyGPSDictionary] as? [CFString: Any])
        XCTAssertEqual(originalGPS[kCGImagePropertyGPSLatitude] as? Double, 1.0)
        XCTAssertEqual(before[kCGImagePropertyPixelWidth] as? Int, 3_072)

        let output = try XCTUnwrap(FeedbackClient.jpegData(input))
        let result = try XCTUnwrap(CGImageSourceCreateWithData(output as CFData, nil))
        let type = try XCTUnwrap(CGImageSourceGetType(result))
        XCTAssertEqual(type as String, UTType.jpeg.identifier)
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(result, 0, nil))
        XCTAssertLessThanOrEqual(max(image.width, image.height), 2_048)
        let after = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(result, 0, nil) as? [CFString: Any])
        XCTAssertNil(after[kCGImagePropertyGPSDictionary])
        let exif = after[kCGImagePropertyExifDictionary] as? [CFString: Any]
        XCTAssertNil(exif?[kCGImagePropertyExifDateTimeOriginal])
    }

    func testCrashMetadataNormalizesIPadOSAndBuild() {
        let os = AirCrashReports.operatingSystem("iPhone OS 17.1 (Build 21B80)", model: "iPad1,1")
        XCTAssertEqual(os.name, "iPadOS")
        XCTAssertEqual(os.version, "17.1")
        XCTAssertEqual(os.build, "21B80")
    }

    private func syntheticJPEG(width: Int = 192, properties: [CFString: Any] = [:]) throws -> Data {
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: 192, bitsPerComponent: 8,
                                              bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.fill(CGRect(x: 0, y: 0, width: context.width, height: context.height))
        let image = try XCTUnwrap(context.makeImage())
        let data = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data as CFMutableData,
                                                                          UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return data as Data
    }
}

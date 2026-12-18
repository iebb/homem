// AirFeedback's client, adapted to use one metadata-free image pipeline on all three platforms.
import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers
#if canImport(UIKit)
import UIKit
#endif

enum FeedbackConfig {
    // Public ingestion keys only. Never use a Memoh session or a management credential here.
    #if DEBUG || targetEnvironment(simulator)
    static let appKey = "local-sample-only"
    #else
    static let appKey = "local-sample-only"
    #endif
    static let endpoint = URL(string: "http://127.0.0.1:18769/v1/ingest/feedback")!
    static let crashEndpoint = "http://127.0.0.1:18769/v1/ingest/crashes"
    static let teamID = "7P8CLHDH5G"
    static let maximumImages = 4
    static let maximumImageBytes = 8 * 1024 * 1024
    static let maximumCharacters = 4_000

    static func startCrashReports() {
        AirCrashReports.start(apiKey: appKey, endpoint: crashEndpoint, teamID: teamID)
    }
}

enum FeedbackClient {
    enum Failure: Error { case invalidReport, rejected }

    // Feedback is independent of the workspace. No cookies, cached responses,
    // credential store, or automatic redirects to a different recipient.
    private final class OnlyIngestion: NSObject, URLSessionTaskDelegate, Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForResource = 90
        return URLSession(configuration: config, delegate: OnlyIngestion(), delegateQueue: nil)
    }()

    static func canSend(message: String, images: [Data]) -> Bool {
        message.utf16.count <= FeedbackConfig.maximumCharacters &&
        (!message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !images.isEmpty) &&
        images.count <= FeedbackConfig.maximumImages &&
        images.allSatisfy { !$0.isEmpty && $0.count <= FeedbackConfig.maximumImageBytes }
    }

    /// Accept only the selected message and re-encoded attachments. No session,
    /// conversation, server address, diagnostic logs or automatic screenshots.
    @MainActor
    static func body(message: String, images: [Data]) throws -> Data {
        guard canSend(message: message, images: images) else { throw Failure.invalidReport }
        let info = Bundle.main.infoDictionary ?? [:]
        #if os(macOS)
        let osVersion = "macOS " + ProcessInfo.processInfo.operatingSystemVersionString
        #else
        let osVersion = "\(UIDevice.current.systemName) \(UIDevice.current.systemVersion)"
        #endif
        let body: [String: Any] = [
            "message": message,
            "appVersion": info["CFBundleShortVersionString"] as? String ?? "",
            "appBuild": info["CFBundleVersion"] as? String ?? "",
            "deviceModel": deviceModel,
            "osVersion": osVersion,
            "locale": Locale.current.identifier,
            "images": images.map { ["mediaType": "image/jpeg", "data": $0.base64EncodedString()] },
        ]
        return try JSONSerialization.data(withJSONObject: body)
    }

    static func send(message: String, images: [Data]) async throws {
        let bytes = try await body(message: message, images: images)
        var request = URLRequest(url: FeedbackConfig.endpoint)
        request.httpMethod = "POST"
        request.setValue("Bearer \(FeedbackConfig.appKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = bytes
        request.timeoutInterval = 60
        // The proof signs these exact bytes; none is fine (stored unverified).
        let proof = await AirDeviceProof.headers(
            for: bytes, endpoint: FeedbackConfig.endpoint, appKey: FeedbackConfig.appKey, teamID: FeedbackConfig.teamID
        )
        for (name, value) in proof {
            request.setValue(value, forHTTPHeaderField: name)
        }

        try Task.checkCancellation()
        let (_, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw Failure.rejected }
        if !proof.isEmpty {
            await AirDeviceProof.handle(status: http.value(forHTTPHeaderField: "X-Attest-Status"))
        }
        guard (200 ..< 300).contains(http.statusCode) else { throw Failure.rejected }
    }

    /// Downsample before decoding full-size photos. Encode from pixels to avoid
    /// copying the original file's name, EXIF, GPS and other private metadata.
    static func jpegData(_ data: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 2048,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let pixels = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, pixels, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        guard CGImageDestinationFinalize(destination), output.length > 0,
              output.length <= FeedbackConfig.maximumImageBytes else { return nil }
        return output as Data
    }

    /// The hardware identifier (`iPhone17,2`), which is what a bug report needs;
    /// `UIDevice.model` only says "iPhone".
    private static var deviceModel: String {
        #if os(macOS)
        // uname reports CPU architecture on a Mac, not its hardware model.
        var size = 0
        if sysctlbyname("hw.model", nil, &size, nil, 0) == 0, size > 1 {
            var bytes = [UInt8](repeating: 0, count: size)
            let result = bytes.withUnsafeMutableBytes { buffer in
                sysctlbyname("hw.model", buffer.baseAddress, &size, nil, 0)
            }
            if result == 0 { return String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self) }
        }
        return "Mac"
        #else
        var system = utsname()
        uname(&system)
        return withUnsafeBytes(of: &system.machine) { buffer in
            String(decoding: buffer.prefix { $0 != 0 }, as: UTF8.self)
        }
        #endif
    }
}

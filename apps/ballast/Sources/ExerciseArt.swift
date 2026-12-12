// ExerciseArt — Local, optional illustrations keyed by the explicitly selected variant.
// INVARIANT: Only decoded pixels and bounded frame delays reach the protected store.
// WHY: A calendar, an agent and the Watch never receive image data or file URLs.

import Foundation
import BulkheadHealth
import CryptoKit
import ImageIO
import UniformTypeIdentifiers

actor ExerciseArt {
    static let shared = ExerciseArt()
    private let folder: URL
    private let sizeLimit = 12 * 1024 * 1024

    init(folder: URL = URL.applicationSupportDirectory.appending(path: "ExerciseArt")) {
        self.folder = folder
    }

    struct Clip: Sendable {
        let id = UUID()
        let frames: [CGImage]
        let durations: [Double]
    }

    enum Problem: LocalizedError {
        case invalid
        var errorDescription: String? {
            "Choose a still image or animated GIF up to 12 MB, 120 frames and 40 megapixels in total."
        }
    }

    private func file(_ id: String) -> URL {
        let key = SHA256.hash(data: Data(id.utf8)).map { String(format: "%02x", $0) }.joined()
        return folder.appending(path: key)
    }

    func hasOverride(_ id: String) -> Bool { FileManager.default.fileExists(atPath: file(id).path) }

    func remove(_ id: String) throws {
        if hasOverride(id) { try FileManager.default.removeItem(at: file(id)) }
    }

    func save(_ clip: Clip, for id: String) throws {
        let data = NSMutableData()
        let animated = clip.frames.count > 1
        let type = animated ? UTType.gif : UTType.png
        guard let output = CGImageDestinationCreateWithData(data, type.identifier as CFString, clip.frames.count, nil)
        else { throw Problem.invalid }
        for (image, duration) in zip(clip.frames, clip.durations) {
            let values = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: duration]]
            CGImageDestinationAddImage(output, image, animated ? values as CFDictionary : nil)
        }
        guard CGImageDestinationFinalize(output), data.length <= sizeLimit else { throw Problem.invalid }
        var directory = folder
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var attributes = URLResourceValues()
        attributes.isExcludedFromBackup = true
        try directory.setResourceValues(attributes)
        try (data as Data).write(to: file(id), options: [.atomic, .completeFileProtection])
    }

    func prepare(_ url: URL) throws -> Clip {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let info = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard url.isFileURL, info.isRegularFile == true, (info.fileSize ?? Int.max) <= sizeLimit else { throw Problem.invalid }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        guard let data = try handle.read(upToCount: sizeLimit + 1), data.count <= sizeLimit,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let type = CGImageSourceGetType(source) as String?,
              [UTType.png, .jpeg, .heic, .gif, .webP].contains(where: { $0.identifier == type }),
              CGImageSourceGetCount(source) == 1 || type == UTType.gif.identifier else { throw Problem.invalid }
        return try decode(source, thumbnail: false)
    }

    func load(_ id: String, pose: String? = nil, thumbnail: Bool = false) -> Clip? {
        if let local = CGImageSourceCreateWithURL(file(id) as CFURL, nil),
           let result = try? decode(local, thumbnail: thumbnail) { return result }
        guard StrengthLibrary.standard.contains(where: { $0.id == id }) else { return nil }
        let name = id == "plank" ? "hold" : (pose ?? (["bench.bar", "hinge.deadlift"].contains(id) ? "start" : "end"))
        guard let url = Bundle.main.url(forResource: "\(id)-\(name)", withExtension: "webp", subdirectory: "ExerciseArt"),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return try? decode(source, thumbnail: thumbnail)
    }

    private func decode(_ source: CGImageSource, thumbnail: Bool) throws -> Clip {
        let count = thumbnail ? 1 : CGImageSourceGetCount(source)
        guard (1...120).contains(count) else { throw Problem.invalid }
        var images = [CGImage](), durations = [Double]()
        var available = 40_000_000
        let limit = thumbnail ? 512 : (count == 1 ? 1600 : min(720, Int(sqrt(12_000_000 / Double(count)))))
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                       kCGImageSourceThumbnailMaxPixelSize: limit,
                                       kCGImageSourceCreateThumbnailWithTransform: true,
                                       kCGImageSourceShouldCacheImmediately: true]
        for index in 0..<count {
            try Task.checkCancellation()
            guard let meta = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any],
                  let width = meta[kCGImagePropertyPixelWidth] as? Int, (1...16384).contains(width),
                  let height = meta[kCGImagePropertyPixelHeight] as? Int, (1...16384).contains(height),
                  width * height <= available,
                  let image = CGImageSourceCreateThumbnailAtIndex(source, index, options as CFDictionary)
            else { throw Problem.invalid }
            available -= width * height
            images.append(image)
            let gif = meta[kCGImagePropertyGIFDictionary] as? [CFString: Any]
            durations.append(min(10, max(0.04, gif?[kCGImagePropertyGIFDelayTime] as? Double ?? 0.1)))
        }
        return Clip(frames: images, durations: durations)
    }
}

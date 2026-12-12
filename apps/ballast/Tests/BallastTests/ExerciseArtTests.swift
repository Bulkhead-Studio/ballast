// ExerciseArtTests — Verify the pixels-only import and bundled coverage offline.
// INVARIANT: Tests never read or write the user's media directory.
// WHY: The original file and any embedded location must stay outside the private library.

#if targetEnvironment(simulator)
import Testing
import Foundation
import CoreGraphics
import UniformTypeIdentifiers
import ImageIO
import BulkheadHealth
@testable import Ballast

@Test func exercisePortraitsAndCustomMediaStaySeparate() async throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let folder = dir.appending(path: "clean")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let store = ExerciseArt(folder: folder)
    for variant in StrengthLibrary.standard {
        let image = await store.load(variant.id, thumbnail: true)
        #expect((image == nil) == (variant.id == "squat.split"))
    }
    let image = try #require(await store.load("bench.db", thumbnail: true)?.frames.first)
    let input = dir.appending(path: "source")
    let variant = UUID().uuidString
    for format in [UTType.jpeg, .gif] {
        let count = format == .gif ? 2 : 1
        let destination = try #require(CGImageDestinationCreateWithURL(input as CFURL, format.identifier as CFString, count, nil))
        for _ in 0..<count {
            let meta: [CFString: Any] = [kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 1.0,
                                                                         kCGImagePropertyGPSLatitudeRef: "N"],
                                         kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.3]]
            CGImageDestinationAddImage(destination, image, meta as CFDictionary)
        }
        #expect(CGImageDestinationFinalize(destination))
        let clip = try await store.prepare(input)
        #expect(clip.frames.count == count)
        #expect(await store.hasOverride(variant) == (format == .gif))
        try await store.save(clip, for: variant)
        let actual = try #require(await store.load(variant))
        #expect(actual.frames.count == count)
        if format == .gif { #expect(abs(actual.durations[0] - 0.3) < 0.01) }
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        #expect(files.count == 1)
        let file = try #require(files.first)
        let source = try #require(CGImageSourceCreateWithURL(file as CFURL, nil))
        let meta = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        #expect(meta?[kCGImagePropertyGPSDictionary] == nil)
    }
    try Data(repeating: 0, count: 128).write(to: input)
    await #expect(throws: ExerciseArt.Problem.self) { try await store.prepare(input) }
    try Data(repeating: 0, count: 12 * 1024 * 1024 + 1).write(to: input)
    await #expect(throws: ExerciseArt.Problem.self) { try await store.prepare(input) }
    try await store.remove(variant)
    #expect(await store.load(variant) == nil)
}
#endif

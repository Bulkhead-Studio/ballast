// Atomic shared App Group storage for CompiledPack and pasteboard SMS parsing.
// INVARIANT: ILMessageFilterExtension ONLY calls loadReadOnly(appGroupID:).
// Main app and AppIntents write atomically via save(_:appGroupID:).

import Foundation

public enum PackStorageLocation: String, Sendable, Equatable {
    case appGroup = "app_group"
    case localFallback = "local_fallback"
    case unavailable = "unavailable"
}

public struct PackStorageStatus: Sendable, Equatable {
    public let location: PackStorageLocation
    public let fileExists: Bool
    public let byteCount: Int
    public let modifiedAt: Date?

    public var isSharedWithExtension: Bool {
        location == .appGroup && fileExists
    }

    public init(
        location: PackStorageLocation,
        fileExists: Bool,
        byteCount: Int,
        modifiedAt: Date?
    ) {
        self.location = location
        self.fileExists = fileExists
        self.byteCount = byteCount
        self.modifiedAt = modifiedAt
    }
}

public enum PackLoadSource: String, Sendable, Equatable {
    case appGroupFile = "app_group_file"
    case localFallbackFile = "local_fallback_file"
    case starterDefault = "starter_default"
}

public struct PackLoadResult: Sendable, Equatable {
    public let pack: CompiledPack
    public let source: PackLoadSource

    public init(pack: CompiledPack, source: PackLoadSource) {
        self.pack = pack
        self.source = source
    }
}

public enum SharedPackStore {
    public static let packFilename = "compiled_pack.json"

    static func resolveContainer(appGroupID: String) -> (location: PackStorageLocation, url: URL?) {
        if let url = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupID) {
            return (.appGroup, url)
        }
        // Simulator / CLI fallback when App Group entitlement isn't provisioned yet.
        if let fallback = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Messanen", isDirectory: true) {
            return (.localFallback, fallback)
        }
        return (.unavailable, nil)
    }

    public static func containerURL(appGroupID: String) -> URL? {
        resolveContainer(appGroupID: appGroupID).url
    }

    public static func packURL(appGroupID: String) -> URL? {
        containerURL(appGroupID: appGroupID)?.appendingPathComponent(packFilename)
    }

    /// Inspects whether `compiled_pack.json` exists in the real App Group container (readable by
    /// `MessanenFilter`) versus a local fallback directory, plus its on-disk size and timestamp.
    public static func storageStatus(appGroupID: String) -> PackStorageStatus {
        let resolved = resolveContainer(appGroupID: appGroupID)
        return storageStatus(location: resolved.location, directory: resolved.url)
    }

    static func storageStatus(location: PackStorageLocation, directory: URL?) -> PackStorageStatus {
        guard let dir = directory else {
            return PackStorageStatus(location: .unavailable, fileExists: false, byteCount: 0, modifiedAt: nil)
        }
        let fileURL = dir.appendingPathComponent(packFilename)
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return PackStorageStatus(location: location, fileExists: false, byteCount: 0, modifiedAt: nil)
        }
        let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path)
        let bytes = (attrs?[.size] as? NSNumber)?.intValue ?? 0
        let modified = attrs?[.modificationDate] as? Date
        return PackStorageStatus(location: location, fileExists: true, byteCount: bytes, modifiedAt: modified)
    }

    /// Read-only load returning both the pack and its origin (safe inside ILMessageFilterExtension).
    public static func loadReadOnlyWithSource(appGroupID: String) -> PackLoadResult {
        let resolved = resolveContainer(appGroupID: appGroupID)
        return loadReadOnlyWithSource(location: resolved.location, directory: resolved.url)
    }

    static func loadReadOnlyWithSource(location: PackStorageLocation, directory: URL?) -> PackLoadResult {
        guard let url = directory?.appendingPathComponent(packFilename),
              let data = try? Data(contentsOf: url, options: [.mappedIfSafe]),
              let pack = try? JSONDecoder().decode(CompiledPack.self, from: data),
              pack.schemaVersion == CompiledPack.currentSchemaVersion
        else {
            return PackLoadResult(pack: StarterPack.makeDefault(), source: .starterDefault)
        }
        let source: PackLoadSource = (location == .appGroup) ? .appGroupFile : .localFallbackFile
        return PackLoadResult(pack: pack, source: source)
    }

    /// Read-only load safe inside ILMessageFilterExtension's restricted sandbox.
    public static func loadReadOnly(appGroupID: String) -> CompiledPack {
        loadReadOnlyWithSource(appGroupID: appGroupID).pack
    }

    /// Atomic write (write temp file + replace) so the extension never observes a half-written JSON file.
    public static func save(_ pack: CompiledPack, appGroupID: String) throws {
        let resolved = resolveContainer(appGroupID: appGroupID)
        try save(pack, toDirectory: resolved.url)
    }

    static func save(_ pack: CompiledPack, toDirectory dir: URL?) throws {
        guard let dir else {
            throw CocoaError(.fileNoSuchFile)
        }
        let dest = dir.appendingPathComponent(packFilename)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(pack)
        #if os(iOS)
        let writeOptions: Data.WritingOptions = [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        #else
        let writeOptions: Data.WritingOptions = [.atomic]
        #endif
        try data.write(to: dest, options: writeOptions)
    }

    /// Parses a copied SMS snippet from Messages.app into (sender, body) if possible.
    /// Supports both "Sender: body", "Sender\nbody", or raw body-only paste.
    public static func parseClipboardSMS(_ raw: String) -> SMSMessage? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 4, trimmed.count <= 2000 else { return nil }

        let lines = trimmed.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }

        if lines.count >= 2 && lines[0].count <= 32 && !lines[0].contains("http") {
            let first = lines[0]
                .replacingOccurrences(of: "Maybe Spam:", with: "", options: .caseInsensitive)
                .trimmingCharacters(in: .whitespaces)
            let body = lines.dropFirst().joined(separator: "\n")
            return SMSMessage(sender: first, body: body)
        }

        return SMSMessage(sender: "", body: trimmed)
    }
}

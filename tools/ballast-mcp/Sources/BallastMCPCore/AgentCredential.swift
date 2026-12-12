// AgentCredential — one file per private Ballast MCP process, outside the shared container.
// INVARIANT: Never take a credential in argv, log it, or cache it across HTTP calls.
// WHY: Removing the file must disable the next request even while iCloud is offline.

import BulkheadHealth
import CryptoKit
import Darwin
import Foundation

public struct AgentCredential: Sendable {
    private let file: URL
    private let agentID: String
    private static let unavailable = AgentAccessError.invalidArguments("Expected a private token file for this agent.")

    public static func issue(to file: URL, agentID: String) throws {
        guard TrainingCalendar.validAgentID(agentID) else { throw unavailable }
        let nonce = SymmetricKey(size: .bits256).withUnsafeBytes { raw in
            raw.map { String(format: "%02x", $0) }.joined()
        }
        let fd = open(file.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw AgentAccessError.invalidArguments("Choose an unused path in a private local directory.") }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do {
            try handle.write(contentsOf: Data("\(agentID).\(nonce)".utf8))
            try handle.close()
        } catch {
            try? FileManager.default.removeItem(at: file)
            throw unavailable
        }
    }

    init(file: URL, agentID: String) throws {
        self.file = file
        self.agentID = agentID
        guard TrainingCalendar.validAgentID(agentID), digest() != nil else { throw Self.unavailable }
    }

    static func privateData(_ file: URL, limit: Int) -> Data? {
        let fd = open(file.path, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == geteuid(), info.st_mode & S_IFMT == S_IFREG,
              info.st_mode & 0o077 == 0, info.st_size > 0, info.st_size <= limit else { return nil }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        guard let data = try? file.read(upToCount: limit + 1), data.count == info.st_size else { return nil }
        return data
    }

    private func digest() -> SHA256.Digest? {
        guard let data = Self.privateData(file, limit: 129), data.count == agentID.utf8.count + 65,
              let token = String(data: data, encoding: .ascii), token.hasPrefix(agentID + "."),
              token.dropFirst(agentID.utf8.count + 1).wholeMatch(of: /[a-f0-9]{64}/) != nil else { return nil }
        return SHA256.hash(data: data)
    }

    func accepts(_ authorization: String?) -> Bool {
        guard let parts = authorization?.split(separator: " ", maxSplits: 1), parts.count == 2,
              parts[0].lowercased() == "bearer", let expected = digest() else { return false }
        return SHA256.hash(data: Data(parts[1].utf8)) == expected
    }
}

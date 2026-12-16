// RippleIPC — Relay individual MCP calls to the running Ballast menu-bar app.
// INVARIANT: Both ends run as the same local user. Only the app opens the encrypted Health cache.
// WHY: A worker started before Pause or Quit must have no independent route to data.
#if os(macOS)
import BulkheadHealth
import Foundation
import Darwin

public struct RippleCall: Codable, Sendable {
    public let agentID: String
    let privateHTTP: Bool
    let request: MCPRequest

    public func answer(store: (any HealthContainerStore)?, hasHealth: Bool,
                       drafts: TrainingDrafts = TrainingDrafts()) async -> MCPResponse? {
        guard request.id != nil else { return nil }
        guard TrainingCalendar.validAgentID(agentID), let store else { return unavailable }
        let server = BallastMCPServer(store: store, agentID: agentID, hasHealth: hasHealth, drafts: drafts)
        if privateHTTP { return await server.handlePrivate(request) }
        return await server.handle(request)
    }

    public var unavailable: MCPResponse? {
        guard let id = request.id else { return nil }
        if request.method == "tools/list" {
            let result = MCPResponse(id: id, result: .object(["tools": .array([])]))
            return request.usesModernProtocol ? result.completeResult(for: request.method) : result
        }
        return MCPResponse(id: id, error: .init(code: -32002, message: "Open Ballast on your Mac and check pairing and agent access."))
    }
}

public final class RippleIPC: Sendable {
    private let source: any DispatchSourceRead
    public typealias Handler = @Sendable (RippleCall) async -> MCPResponse?
    private static let requestLimit = 2 * 1024 * 1024
    private static let responseLimit = 32 * 1024 * 1024

    public static var socketPath: String {
        // Agent launchers can override TMPDIR. Resolve the OS user directory in both processes.
        var bytes = [CChar](repeating: 0, count: Int(PATH_MAX))
        let count = confstr(_CS_DARWIN_USER_TEMP_DIR, &bytes, bytes.count)
        guard count > 1, count <= bytes.count else { return "" }
        let root = bytes.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
        return URL(fileURLWithPath: root).appendingPathComponent("studio.bulkhead.ballast.sock").path
    }

    public init(path: String = RippleIPC.socketPath, handler: @escaping Handler) throws {
        let fd = try Self.socket()
        do {
            try Self.withAddress(path) { address, size in
                if bind(fd, address, size) != 0 {
                    // A crashed app leaves a socket. Never evict a live listener or another file.
                    guard errno == EADDRINUSE else { throw POSIXError(.EADDRINUSE) }
                    var info = stat()
                    guard lstat(path, &info) == 0, info.st_uid == geteuid(), info.st_mode & S_IFMT == S_IFSOCK,
                          connect(fd, address, size) != 0, errno == ECONNREFUSED,
                          unlink(path) == 0, bind(fd, address, size) == 0 else { throw POSIXError(.EADDRINUSE) }
                }
                guard chmod(path, 0o600) == 0, listen(fd, 16) == 0,
                      fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else { throw POSIXError(.EACCES) }
            }
        } catch { close(fd); throw error }
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .init(label: "Ballast.MCP"))
        let slots = DispatchSemaphore(value: 12)
        source.setCancelHandler { close(fd); unlink(path) }
        source.setEventHandler {
            let peer = accept(fd, nil, nil)
            guard peer >= 0 else { return }
            guard slots.wait(timeout: .now()) == .success else { close(peer); return }
            DispatchQueue.global(qos: .userInitiated).async {
                guard (try? Self.authorize(peer)) != nil,
                      let bytes = try? Self.read(peer, limit: Self.requestLimit),
                      let call = try? JSONDecoder().decode(RippleCall.self, from: bytes) else {
                    close(peer); slots.signal(); return
                }
                Task {
                    let reply = await handler(call)
                    DispatchQueue.global(qos: .userInitiated).async {
                        defer { close(peer); slots.signal() }
                        guard let reply, let body = try? JSONEncoder().encode(reply), body.count <= Self.responseLimit else { return }
                        try? Self.write(body, to: peer)
                    }
                }
            }
        }
        self.source = source
        source.resume()
    }

    deinit { source.cancel() }

    static func send(_ call: RippleCall, path: String = socketPath) async -> MCPResponse? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let fd = try socket()
                    defer { close(fd) }
                    try withAddress(path) { address, size in
                        guard connect(fd, address, size) == 0 else { throw POSIXError(.ECONNREFUSED) }
                    }
                    try authorize(fd)
                    let body = try JSONEncoder().encode(call)
                    guard body.count <= requestLimit else { throw POSIXError(.EMSGSIZE) }
                    try write(body, to: fd)
                    let reply = try JSONDecoder().decode(MCPResponse.self, from: read(fd, limit: responseLimit))
                    guard reply.id == call.request.id else { throw POSIXError(.EINVAL) }
                    continuation.resume(returning: reply)
                } catch {
                    continuation.resume(returning: call.unavailable)
                }
            }
        }
    }

    private static func socket() throws -> Int32 {
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw POSIXError(.EIO) }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        return fd
    }

    private static func withAddress(_ path: String, _ body: (UnsafePointer<sockaddr>, socklen_t) throws -> Void) throws {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let size = MemoryLayout<sockaddr_un>.size
        address.sun_len = UInt8(size)
        let bytes = Array(path.utf8) + [0]
        guard !path.isEmpty, !path.utf8.contains(0), bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else { throw POSIXError(.ENAMETOOLONG) }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        try withUnsafePointer(to: &address) { ptr in
            try ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { try body($0, socklen_t(size)) }
        }
    }

    private static func authorize(_ fd: Int32) throws {
        var user = uid_t(), group = gid_t()
        var on: Int32 = 1, timeout = timeval(tv_sec: 20, tv_usec: 0)
        let n = socklen_t(MemoryLayout<timeval>.stride)
        guard getpeereid(fd, &user, &group) == 0, user == geteuid(),
              fcntl(fd, F_SETFL, 0) == 0, fcntl(fd, F_SETFD, FD_CLOEXEC) == 0,
              setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, 4) == 0,
              setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, n) == 0,
              setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, n) == 0 else { throw POSIXError(.EACCES) }
    }

    private static func write(_ body: Data, to fd: Int32) throws {
        try body.withUnsafeBytes { buffer in
            var sent = 0
            while sent < buffer.count {
                let count = Darwin.write(fd, buffer.baseAddress!.advanced(by: sent), buffer.count - sent)
                guard count > 0 else { throw POSIXError(.EPIPE) }
                sent += count
            }
        }
        shutdown(fd, SHUT_WR)
    }

    private static func read(_ fd: Int32, limit: Int) throws -> Data {
        var bytes = Data(), buffer = [UInt8](repeating: 0, count: 32_768)
        while true {
            let n = Darwin.read(fd, &buffer, buffer.count)
            if n == 0 { return bytes }
            guard n > 0, bytes.count + n <= limit else { throw POSIXError(.EMSGSIZE) }
            bytes.append(buffer, count: n)
        }
    }
}
#endif

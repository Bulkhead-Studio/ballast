// RippleLinkTransport — Transfer one snapshot over a local, mutually authenticated TLS connection.
// INVARIANT: Accept only the paired ECDHE-PSK suite, with fresh handshakes and bounded frames.
// WHY: Bonjour locates a peer. Only the Mac’s cache commit can acknowledge a successful sync.

#if os(macOS) || os(iOS)
import CryptoKit
import Foundation
import Network
import Security
import Synchronization

public struct RippleDelivery: Sendable {
    public let data: Data
    public let acknowledge: @Sendable (Bool) -> Void
}

extension RippleLink {
    public static func send(_ data: Data, root: URL) async throws {
        let identity = device(root)
        try await RippleTransport(identity, role: .phone).send(data)
    }

    public static func listen(root: URL) throws -> AsyncThrowingStream<RippleDelivery, Error> {
        try RippleTransport(device(root), role: .mac).listen()
    }
}

struct RippleTransport: Sendable {
    private let identity: RippleIdentity
    private let session: RippleIdentity.Session
    private let name: String
    private static let suite = tls_ciphersuite_t(rawValue: UInt16(TLS_ECDHE_PSK_WITH_CHACHA20_POLY1305_SHA256))!
    private static let queue = DispatchQueue(label: "studio.bulkhead.ballast.ripple", qos: .utility)

    init(_ identity: RippleIdentity, role: RippleIdentity.Role) throws {
        let session = try identity.session(for: role)
        self.session = session
        self.identity = identity
        let tag = HMAC<SHA256>.authenticationCode(for: Data("bonjour".utf8), using: session.key)
        name = "Ballast-" + tag.prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    private func parameters() -> NWParameters {
        let options = NWProtocolTLS.Options()
        let tls = options.securityProtocolOptions
        let key = session.key.withUnsafeBytes { DispatchData(bytes: $0) }
        let id = Data(name.utf8).withUnsafeBytes { DispatchData(bytes: $0) }
        sec_protocol_options_add_pre_shared_key(tls, key as __DispatchData, id as __DispatchData)
        sec_protocol_options_set_min_tls_protocol_version(tls, .TLSv12)
        sec_protocol_options_set_max_tls_protocol_version(tls, .TLSv12)
        sec_protocol_options_append_tls_ciphersuite(tls, Self.suite)
        sec_protocol_options_set_tls_resumption_enabled(tls, false)
        sec_protocol_options_set_tls_tickets_enabled(tls, false)
        let parameters = NWParameters(tls: options)
        parameters.prohibitedInterfaceTypes = [.cellular]
        parameters.includePeerToPeer = true
        return parameters
    }

    func send(_ data: Data, to endpoint: NWEndpoint? = nil) async throws {
        guard (1...RippleLink.maximumBytes).contains(data.count) else { throw RippleLinkError.invalidSize }
        let peer = endpoint ?? .service(name: name, type: RippleLink.serviceType, domain: "local.", interface: nil)
        let connection = NWConnection(to: peer, using: parameters())
        try await exchange(connection) { _ in
            try verify(.phone)
            var length = UInt32(data.count).bigEndian
            try await connection.write(withUnsafeBytes(of: &length) { Data($0) })
            try await connection.write(data)
            guard try await connection.readExactly(1).first == 1 else { throw RippleLinkError.rejected }
        }
    }

    func listen(onReady: (@Sendable (NWEndpoint.Port) -> Void)? = nil) throws -> AsyncThrowingStream<RippleDelivery, Error> {
        let params = parameters()
        params.acceptLocalOnly = true
        // The loopback test supplies a port callback instead of advertising a Bonjour service.
        if onReady != nil { params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any) }
        let listener = try NWListener(using: params)
        if onReady == nil {
            var service = NWListener.Service(name: name, type: RippleLink.serviceType)
            service.noAutoRename = true
            listener.service = service
        }
        let peers = Mutex<[ObjectIdentifier: NWConnection]?>([:])
        return AsyncThrowingStream(bufferingPolicy: .bufferingOldest(1)) { events in
            events.onTermination = { _ in
                listener.cancel()
                peers.withLock { connections in
                    connections?.values.forEach { $0.forceCancel() }
                    connections = nil
                }
            }
            listener.stateUpdateHandler = { [weak listener] state in
                switch state {
                case .ready: if let port = listener?.port { onReady?(port) }
                case .failed: events.finish(throwing: RippleLinkError.unavailable)
                case .waiting: break // Network.framework resumes the listener when a route becomes available.
                case .cancelled: events.finish()
                default: break
                }
            }
            listener.newConnectionHandler = { connection in
                let id = ObjectIdentifier(connection)
                let allowed = peers.withLock { connections in
                    guard let count = connections?.count, count < 2 else { return false }
                    connections?[id] = connection
                    return true
                }
                guard allowed else { connection.cancel(); return }
                Task {
                    defer { peers.withLock { $0?[id] = nil } }
                    // A malformed frame or expired connection is not a listener failure.
                    try? await exchange(connection) { ack in
                        let count = try await connection.readExactly(4).reduce(0) { $0 << 8 | Int($1) }
                        guard (1...RippleLink.maximumBytes).contains(count) else { throw RippleLinkError.invalidSize }
                        let data = try await connection.readExactly(count)
                        try verify(.mac)
                        let delivery = RippleDelivery(data: data) { success in
                            ack.continuation.yield(success)
                            ack.continuation.finish()
                        }
                        guard case .enqueued = events.yield(delivery) else { throw RippleLinkError.unavailable }
                        var iterator = ack.stream.makeAsyncIterator()
                        guard let saved = await iterator.next() else { return }
                        try await connection.write(Data([saved ? 1 : 0]))
                    }
                }
            }
            listener.start(queue: Self.queue)
        }
    }

    private func verify(_ role: RippleIdentity.Role) throws {
        try Task.checkCancellation()
        let current = try identity.session(for: role)
        guard current.id == session.id, current.key == session.key else { throw RippleLinkError.changed }
    }

    private func exchange(
        _ connection: NWConnection,
        body: @Sendable ((stream: AsyncStream<Bool>, continuation: AsyncStream<Bool>.Continuation)) async throws -> Void
    ) async throws {
        let ready = AsyncStream<Void>.makeStream()
        let ack = AsyncStream<Bool>.makeStream(bufferingPolicy: .bufferingOldest(1))
        connection.stateUpdateHandler = { state in
            switch state {
            case .ready: ready.continuation.yield(())
            case .waiting(.tls), .failed, .cancelled:
                ready.continuation.finish()
                ack.continuation.finish()
            default: break
            }
        }
        let timeout = Task {
            try await Task.sleep(for: .seconds(12))
            connection.forceCancel()
        }
        defer { timeout.cancel(); connection.cancel() }
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            connection.start(queue: Self.queue)
            var iterator = ready.stream.makeAsyncIterator()
            guard await iterator.next() != nil,
                  let tls = connection.metadata(definition: NWProtocolTLS.definition) as? NWProtocolTLS.Metadata,
                  sec_protocol_metadata_get_negotiated_tls_ciphersuite(tls.securityProtocolMetadata) == Self.suite
            else { throw RippleLinkError.unavailable }
            try await body(ack)
        } onCancel: {
            connection.forceCancel()
        }
    }
}

private extension NWConnection {
    func write(_ data: Data) async throws {
        try Task.checkCancellation()
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            send(content: data, completion: .contentProcessed { error in
                if error != nil { continuation.resume(throwing: RippleLinkError.unavailable) }
                else { continuation.resume() }
            })
        }
    }

    func readExactly(_ count: Int) async throws -> Data {
        var result = Data()
        result.reserveCapacity(count)
        while result.count < count {
            try Task.checkCancellation()
            let length = min(65536, count - result.count)
            let chunk: Data = try await withCheckedThrowingContinuation { continuation in
                receive(minimumIncompleteLength: 1, maximumLength: length) { data, _, _, error in
                    guard error == nil, let data, !data.isEmpty else {
                        continuation.resume(throwing: RippleLinkError.unavailable)
                        return
                    }
                    continuation.resume(returning: data)
                }
            }
            result.append(chunk)
        }
        return result
    }
}
#endif

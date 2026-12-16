// StreamableHTTPTransport — private, single-request HTTP over Network.framework.
// INVARIANT: Bind IPv4 loopback only. Every request passes through the private endpoint.
// WHY: Tailscale Serve handles private HTTPS. Each process owns one independent identity.

import BulkheadHealth
import Foundation
import Network

public final class StreamableHTTPTransport: Sendable {
    private let endpoint: PrivateEndpoint
    private let listener: NWListener
    private let queue = DispatchQueue(label: "studio.bulkhead.ballast-mcp.http")
    private let slots = DispatchSemaphore(value: 32)

    public init(store: (any HealthContainerStore)?, agentID: String, port: UInt16,
                tokenFile: URL?, origin: String?, oauthFile: URL? = nil,
                nudge: (any CloudKitPushCoordinating)? = nil) throws {
        endpoint = try PrivateEndpoint(store: store, agentID: agentID, tokenFile: tokenFile, origin: origin,
                                       oauthFile: oauthFile, nudge: nudge)
        guard let boundPort = NWEndpoint.Port(rawValue: port) else {
            throw AgentAccessError.invalidArguments("Expected a TCP port.")
        }
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: boundPort)
        listener = try NWListener(using: params)
    }

    /// Report readiness only after the socket binds. A failed bind must terminate the CLI.
    public func listen() -> AsyncThrowingStream<UInt16, Error> {
        AsyncThrowingStream { events in
            events.onTermination = { [weak self] _ in self?.stop() }
            listener.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready:
                    if let port = self?.listener.port { events.yield(port.rawValue) }
                case .waiting(let error), .failed(let error):
                    events.finish(throwing: error)
                case .cancelled: events.finish()
                default: break
                }
            }
            listener.newConnectionHandler = { [weak self] connection in
                guard let self, let port = listener.port, slots.wait(timeout: .now()) == .success else {
                    connection.cancel()
                    return
                }
                let timeout = Task { [weak connection] in
                    try await Task.sleep(for: .seconds(15))
                    connection?.cancel()
                }
                connection.stateUpdateHandler = { [slots] state in
                    if case .cancelled = state {
                        timeout.cancel()
                        slots.signal()
                    }
                }
                connection.start(queue: queue)
                receive(connection, port: port.rawValue, buffer: Data())
            }
            listener.start(queue: queue)
        }
    }

    public func stop() { listener.cancel() }

    private func receive(_ connection: NWConnection, port: UInt16, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [self] data, _, complete, error in
            guard error == nil, let data, !data.isEmpty else { connection.cancel(); return }
            let bytes = buffer + data
            Task {
                if let reply = await endpoint.respond(to: bytes, port: port) {
                    connection.send(content: reply.wire, completion: .contentProcessed { _ in connection.cancel() })
                } else if complete {
                    connection.cancel()
                } else {
                    receive(connection, port: port, buffer: bytes)
                }
            }
        }
    }
}

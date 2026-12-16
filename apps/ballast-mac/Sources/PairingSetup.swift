// PairingSetup — Ask for iCloud Drive and Bonjour while the user is setting up the Mac.
// INVARIANT: No invitation is created until both operations succeed. No sample data is read.
// WHY: macOS presents each privacy prompt on first use and may leave an operation waiting.
import BulkheadHealth
import Foundation
import Network
import Observation
import dnssd

@MainActor @Observable
final class PairingSetup {
    enum Phase: Equatable {
        case intro, checkingCloud, cloudUnavailable, checkingNetwork, networkDenied, networkUnavailable, ready
    }

    private(set) var phase: Phase = .intro
    @ObservationIgnored private var task: Task<Void, Never>?

    func resumeExistingLink() { phase = .ready }

    func begin(cloud: @escaping @Sendable () async throws -> Void,
               browse: @escaping @MainActor () -> AsyncStream<NWBrowser.State> = PairingSetup.browse,
               invite: @escaping @MainActor () async -> Void) {
        task?.cancel()
        phase = .checkingCloud
        task = Task { [weak self] in
            do { try await cloud() }
            catch {
                if !Task.isCancelled { self?.phase = .cloudUnavailable }
                return
            }
            guard !Task.isCancelled else { return }
            self?.phase = .checkingNetwork
            for await state in browse() {
                guard let self, !Task.isCancelled else { return }
                switch state {
                case .ready:
                    self.phase = .ready
                    await invite()
                    return
                case .failed(let error), .waiting(let error):
                    if case .dns(let code) = error, Int(code) == kDNSServiceErr_PolicyDenied {
                        self.phase = .networkDenied
                    } else {
                        self.phase = .networkUnavailable
                    }
                    // A waiting browser resumes when the user approves the system prompt.
                    if case .failed = state { return }
                case .cancelled: self.phase = .networkUnavailable; return
                default: break
                }
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
        phase = .intro
    }

    deinit { task?.cancel() }

    // macOS has no explicit permission request. Browse only Ballast's service type.
    private static func browse() -> AsyncStream<NWBrowser.State> {
        AsyncStream { continuation in
            let browser = NWBrowser(for: .bonjour(type: RippleLink.serviceType, domain: nil), using: .tcp)
            continuation.onTermination = { _ in browser.cancel() }
            browser.stateUpdateHandler = { state in
                continuation.yield(state)
                switch state {
                case .ready, .failed, .cancelled: continuation.finish()
                default: break
                }
            }
            browser.start(queue: .main)
        }
    }
}

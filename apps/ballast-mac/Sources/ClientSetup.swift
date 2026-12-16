// ClientSetup — Register the bundled stdio worker and install its instructions for local agents.
// INVARIANT: Only the client's own CLI mutates MCP settings. Preserve unknown servers and skills.
// WHY: Connecting a client cannot grant access. The managing phone still owns every permission.

import BulkheadHealth
import Foundation

enum ClientSetup {
    enum Client: String, Identifiable, CaseIterable, Sendable {
        case codex, agy

        var id: String { rawValue }
        var title: String { self == .codex ? "Codex" : "Antigravity" }
        var executable: URL? { locate(in: ClientSetup.searchPaths) }

        func locate(in paths: [URL]) -> URL? {
            paths.lazy.map { $0.appendingPathComponent(rawValue) }.first {
                FileManager.default.isExecutableFile(atPath: $0.path)
            }
        }
    }

    enum State: Equatable, Sendable {
        case absent, available, installed(String), conflict
    }

    enum Failure: LocalizedError {
        case unavailable, conflict, command, skillConflict

        var errorDescription: String? {
            switch self {
            case .unavailable: "Install the client and check the Ballast app location."
            case .conflict: "Check the existing ballast server in this client before changing its connection."
            case .command: "The client couldn’t confirm the change. Check its MCP settings."
            case .skillConflict: "An existing Ballast skill needs attention. Your files were left in place."
            }
        }
    }

    private static let home = FileManager.default.homeDirectoryForCurrentUser
    private static let searchPaths = [home.appendingPathComponent(".local/bin"), URL(filePath: "/opt/homebrew/bin"),
                                      URL(filePath: "/usr/local/bin")]
    private static let clients = Registry(home: home, paths: searchPaths,
        worker: Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/ballast-mcp"))
    private static let skills = Skills(home: home,
        source: Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/AgentSkills/ballast"))

    static func status(_ client: Client) async -> State { await clients.status(client) }
    static func connect(_ client: Client, agentID: String) async throws { try await clients.connect(client, agentID: agentID) }
    static func disconnect(_ client: Client) async throws { try await clients.disconnect(client) }
    static func installSkills() throws { try skills.install() }
    static var skillsInstalled: Bool { skills.installed }

    // Serialize the preflight, CLI invocation and verification across quick menu clicks.
    actor Registry {
        let home: URL
        let paths: [URL]
        let worker: URL

        init(home: URL, paths: [URL], worker: URL) {
            self.home = home
            self.paths = paths
            self.worker = worker
        }

        func status(_ client: Client) -> State {
            guard let executable = client.locate(in: paths) else { return .absent }
            do {
                switch client {
                case .codex:
                    if !FileManager.default.fileExists(atPath: home.appendingPathComponent(".codex").path) {
                        return .available
                    }
                    let data = try run(executable, ["get", "ballast", "--json"], lookup: true)
                    guard let data else { return .available }
                    guard let server = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                          server["name"] as? String == "ballast", server["enabled"] as? Bool == true,
                          let stdio = server["transport"] as? [String: Any], stdio["type"] as? String == "stdio",
                          (stdio["env_vars"] as? [String])?.isEmpty == true,
                          managed(server, allowing: ["name", "enabled", "transport"]),
                          managed(stdio, allowing: ["type", "command", "args", "env_vars"]) else { return .conflict }
                    return identify(stdio)
                case .agy:
                    // AGY has no JSON inspection command. Inspect only its global registration.
                    let url = home.appendingPathComponent(".gemini/config/mcp_config.json")
                    let data: Data
                    do { data = try Data(contentsOf: url) }
                    catch CocoaError.fileReadNoSuchFile { return .available }
                    guard let config = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                          let servers = config["mcpServers"] as? [String: Any] else { return .conflict }
                    guard let value = servers["ballast"] else { return .available }
                    guard let server = value as? [String: Any],
                          server["disabled"] == nil || server["disabled"] as? Bool == false,
                          managed(server, allowing: ["command", "args", "disabled"]) else { return .conflict }
                    return identify(server)
                }
            } catch { return .conflict }
        }

        private func managed(_ fields: [String: Any], allowing keys: Set<String>) -> Bool {
            fields.allSatisfy { keys.contains($0.key) || $0.value is NSNull }
        }

        private func identify(_ server: [String: Any]) -> State {
            guard server["command"] as? String == worker.path, let args = server["args"] as? [String],
                  args.count == 2, args[0] == "--agent-id", valid(args[1]) else { return .conflict }
            return .installed(args[1])
        }

        private func valid(_ id: String) -> Bool {
            TrainingCalendar.validAgentID(id) && id != AgentGrant.builtInID
        }

        func connect(_ client: Client, agentID: String) throws {
            guard valid(agentID), FileManager.default.isExecutableFile(atPath: worker.path),
                  let executable = client.locate(in: paths) else { throw Failure.unavailable }
            let previous = status(client)
            if previous == .installed(agentID) { return }
            guard previous == .available else { throw Failure.conflict }
            if client == .codex {
                try FileManager.default.createDirectory(at: home.appendingPathComponent(".codex"),
                    withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            }
            try run(executable, ["add", "ballast", "--", worker.path, "--agent-id", agentID])
            guard status(client) == .installed(agentID) else { throw Failure.command }
        }

        func disconnect(_ client: Client) throws {
            guard let executable = client.locate(in: paths) else { throw Failure.unavailable }
            let previous = status(client)
            if previous == .available { return }
            guard case .installed = previous else { throw Failure.conflict }
            try run(executable, ["remove", "ballast"])
            guard status(client) == .available else { throw Failure.command }
        }

        @discardableResult
        private func run(_ executable: URL, _ args: [String], lookup: Bool = false) throws -> Data? {
            try Task.checkCancellation()
            let process = Process()
            process.executableURL = executable
            process.arguments = ["mcp"] + args
            process.currentDirectoryURL = home
            // Global client setup must never inherit T3's private per-session profile.
            process.environment = [
                "HOME": home.path, "CODEX_HOME": home.appendingPathComponent(".codex").path,
                "LANG": "en_US.UTF-8", "PATH": (paths.map(\.path) + ["/usr/bin", "/bin"]).joined(separator: ":")
            ]
            let output = Pipe()
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = output
            process.standardError = output
            do { try process.run() } catch { throw Failure.command }
            DispatchQueue.global().asyncAfter(deadline: .now() + 8) {
                if process.isRunning { process.terminate() }
            }
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            if process.terminationStatus == 0 { return data }
            if lookup, process.terminationStatus == 1,
               String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                == "Error: No MCP server named 'ballast' found." { return nil }
            throw Failure.command
        }
    }

    struct Skills {
        let home: URL
        let source: URL
        private var files: FileManager { .default }
        private var locations: [URL] {
            [".agents/skills/ballast", ".gemini/config/skills/ballast"].map { home.appendingPathComponent($0) }
        }

        private func matches(_ url: URL) -> Bool {
            url.resolvingSymlinksInPath() == source.resolvingSymlinksInPath()
        }

        var installed: Bool {
            files.isReadableFile(atPath: source.appendingPathComponent("SKILL.md").path) && locations.allSatisfy(matches)
        }

        func install() throws {
            guard files.isReadableFile(atPath: source.appendingPathComponent("SKILL.md").path) else {
                throw Failure.unavailable
            }
            for location in locations where !matches(location) {
                if files.fileExists(atPath: location.path) ||
                    (try? files.destinationOfSymbolicLink(atPath: location.path)) != nil { throw Failure.skillConflict }
            }
            for location in locations where !matches(location) {
                try files.createDirectory(at: location.deletingLastPathComponent(), withIntermediateDirectories: true)
                try files.createSymbolicLink(at: location, withDestinationURL: source)
            }
            guard installed else { throw Failure.skillConflict }
        }
    }
}

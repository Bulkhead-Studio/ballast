// TelegraphMain — CLI entrypoint for Bulkhead Studio's local Mac MCP server (`telegraph-mcp`).
// INVARIANT: stdout is strictly reserved for MCP JSON-RPC lines in stdio mode; all logs go to stderr.
// WHY: Zero-dependency native macOS runtime bridging iCloud Ballast health data and Watch plans to any MCP agent.

import Foundation
import BulkheadCore
import BulkheadHealth
import TelegraphMCPCore

@main
struct TelegraphMain {
    static func main() async {
        let args = Array(CommandLine.arguments.dropFirst())
        var containerOverride: String?
        var httpBind: String?
        var agentID: String?
        var origin: String?
        var tokenFile: URL?
        var issueFile: URL?
        var oauthFile: URL?
        var enableCloudKitNudge = false

        var idx = 0
        while idx < args.count {
            switch args[idx] {
            case "-h", "--help":
                printUsage()
                return
            case "--version":
                print("\(TelegraphMCPServer.serverName) \(TelegraphMCPServer.serverVersion)")
                return
            case "--container":
                idx += 1
                guard idx < args.count else {
                    writeStderr("telegraph-mcp: --container requires a directory path\n")
                    exit(2)
                }
                containerOverride = args[idx]
            case "--agent-id":
                idx += 1
                guard idx < args.count,
                      TrainingCalendar.validAgentID(args[idx]) else {
                    writeStderr("telegraph-mcp: --agent-id requires 1–64 letters, digits, dots, hyphens or underscores\n")
                    exit(2)
                }
                agentID = args[idx]
            case "--origin", "--token-file", "--issue-token", "--oauth-file":
                let option = args[idx]
                idx += 1
                guard idx < args.count, !args[idx].isEmpty else {
                    writeStderr("telegraph-mcp: missing option value\n")
                    exit(2)
                }
                switch option {
                case "--origin": origin = args[idx]
                case "--token-file": tokenFile = URL(fileURLWithPath: args[idx])
                case "--oauth-file": oauthFile = URL(fileURLWithPath: args[idx])
                default: issueFile = URL(fileURLWithPath: args[idx])
                }
            case "--http":
                idx += 1
                guard idx < args.count else {
                    writeStderr("telegraph-mcp: --http requires <host:port> (e.g. 127.0.0.1:8787)\n")
                    exit(2)
                }
                httpBind = args[idx]
            case "--cloudkit-nudge":
                enableCloudKitNudge = true
            default:
                writeStderr("telegraph-mcp: unknown argument (try --help)\n")
                exit(2)
            }
            idx += 1
        }

        if let issueFile {
            guard let agentID, httpBind == nil, tokenFile == nil, oauthFile == nil, origin == nil,
                  containerOverride == nil, !enableCloudKitNudge else { usageError() }
            do { try AgentCredential.issue(to: issueFile, agentID: agentID) }
            catch { writeStderr("telegraph-mcp: could not create a new private token file\n"); exit(1) }
            return
        }
        let store = CoordinatedContainerFileStore(rootURL: resolveContainerURL(overridePath: containerOverride))
        let nudge: (any CloudKitPushCoordinating)? = enableCloudKitNudge ? LiveCloudKitPushCoordinator() : nil
        if let httpBind {
            let parts = httpBind.split(separator: ":", omittingEmptySubsequences: false)
            guard parts.count == 2, parts[0] == "127.0.0.1", let port = UInt16(parts[1]),
                  let agentID, (tokenFile == nil) != (oauthFile == nil), oauthFile == nil || origin != nil else { usageError() }
            do {
                let transport = try StreamableHTTPTransport(store: store, agentID: agentID, port: port,
                                                           tokenFile: tokenFile, origin: origin, oauthFile: oauthFile, nudge: nudge)
                defer { transport.stop() }
                for try await bound in transport.listen() {
                    writeStderr("telegraph-mcp: private endpoint ready on 127.0.0.1:\(bound)/mcp\n")
                }
            } catch {
                writeStderr("telegraph-mcp: check the listener port, credential and HTTPS origin\n")
                exit(1)
            }
        } else {
            guard let agentID, origin == nil, tokenFile == nil, oauthFile == nil else { usageError() }
            let server = TelegraphMCPServer(store: store, cloudKitNudge: nudge, agentID: agentID)
            writeStderr("telegraph-mcp: stdio ready\n")
            await runStdioLoop(server: server)
        }
    }

    private static func usageError() -> Never {
        writeStderr("telegraph-mcp: invalid option combination (try --help)\n")
        exit(2)
    }

    private static func runStdioLoop(server: TelegraphMCPServer) async {
        while let line = readLine(strippingNewline: true) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }
            guard let inputData = trimmed.data(using: .utf8) else { continue }
            if let responseData = await server.handleJSONData(inputData),
               var out = String(data: responseData, encoding: .utf8) {
                out.append("\n")
                if let bytes = out.data(using: .utf8) {
                    FileHandle.standardOutput.write(bytes)
                }
            }
        }
    }

    private static func resolveContainerURL(overridePath: String?) -> URL {
        if let overridePath, !overridePath.isEmpty {
            return URL(fileURLWithPath: NSString(string: overridePath).expandingTildeInPath, isDirectory: true)
        }
        if let envPath = ProcessInfo.processInfo.environment["TELEGRAPH_CONTAINER_DIR"], !envPath.isEmpty {
            return URL(fileURLWithPath: NSString(string: envPath).expandingTildeInPath, isDirectory: true)
        }
        if let discovered = CoordinatedContainerFileStore.discoverMacOSUbiquityContainerURL() {
            return discovered
        }
        return CoordinatedContainerFileStore.resolveDefaultContainerURL().url
    }

    private static func printUsage() {
        print("""
        Usage: telegraph-mcp --agent-id <id> [options]

        Local Mac MCP server bridging Bulkhead Ballast's private iCloud container to AI agents.

        Options:
          --container <dir>   Override iCloud container Documents directory (or set TELEGRAPH_CONTAINER_DIR)
          --agent-id <id>     Required phone-authorized identity for this server
          --issue-token <file>  Create a private local credential for --agent-id and exit
          --http 127.0.0.1:<port>  Phone-authorized HTTP. Requires a fixed agent ID and credential
          --token-file <file>  Current credential for this worker (mode 0600)
          --oauth-file <file>  Private OAuth binding, instead of --token-file (requires --origin)
          --origin <origin>    Pin the Tailscale Serve HTTPS origin (default direct loopback)
          --cloudkit-nudge    Attempt Private CloudKit silent push record nudge after writing Watch plans
          --version           Print version and exit
          -h, --help          Show this help message
        """)
    }

    private static func writeStderr(_ message: String) {
        if let data = message.data(using: .utf8) {
            FileHandle.standardError.write(data)
        }
    }
}

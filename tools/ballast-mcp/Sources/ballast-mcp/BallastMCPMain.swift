// BallastMCPMain — CLI entrypoint for Bulkhead Studio's local Mac MCP server (`ballast-mcp`).
// INVARIANT: stdout is strictly reserved for MCP JSON-RPC lines in stdio mode; all logs go to stderr.
// WHY: Zero-dependency native macOS runtime relaying local Ballast tools to any MCP agent.

import Foundation
import BulkheadCore
import BulkheadHealth
import BallastMCPCore

@main
struct BallastMCPMain {
    static func main() async {
        let args = Array(CommandLine.arguments.dropFirst())
        #if DEBUG
        var containerOverride: String?
        #endif
        var httpBind: String?
        var agentID: String?
        var origin: String?
        var tokenFile: URL?
        var issueFile: URL?
        var oauthFile: URL?

        var idx = 0
        while idx < args.count {
            switch args[idx] {
            case "-h", "--help":
                printUsage()
                return
            case "--version":
                print("\(BallastMCPServer.serverName) \(BallastMCPServer.serverVersion)")
                return
            #if DEBUG
            case "--container":
                idx += 1
                guard idx < args.count else {
                    writeStderr("ballast-mcp: --container requires a directory path\n")
                    exit(2)
                }
                containerOverride = args[idx]
            #endif
            case "--agent-id":
                idx += 1
                guard idx < args.count,
                      TrainingCalendar.validAgentID(args[idx]) else {
                    writeStderr("ballast-mcp: --agent-id requires 1–64 letters, digits, dots, hyphens or underscores\n")
                    exit(2)
                }
                agentID = args[idx]
            case "--origin", "--token-file", "--issue-token", "--oauth-file":
                let option = args[idx]
                idx += 1
                guard idx < args.count, !args[idx].isEmpty else {
                    writeStderr("ballast-mcp: missing option value\n")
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
                    writeStderr("ballast-mcp: --http requires <host:port> (e.g. 127.0.0.1:8787)\n")
                    exit(2)
                }
                httpBind = args[idx]
            default:
                writeStderr("ballast-mcp: unknown argument (try --help)\n")
                exit(2)
            }
            idx += 1
        }

        if let issueFile {
            guard let agentID, httpBind == nil, tokenFile == nil, oauthFile == nil, origin == nil else { usageError() }
            #if DEBUG
            guard containerOverride == nil else { usageError() }
            #endif
            do { try AgentCredential.issue(to: issueFile, agentID: agentID) }
            catch { writeStderr("ballast-mcp: could not create a new private token file\n"); exit(1) }
            return
        }
        // Only debug interop fixtures may supply a synthetic store. Never fall back to old mirrors.
        let store: CoordinatedContainerFileStore?
        #if DEBUG
        store = containerOverride.map { CoordinatedContainerFileStore(rootURL: URL(fileURLWithPath: $0)) }
        #else
        store = nil
        #endif
        if let httpBind {
            let parts = httpBind.split(separator: ":", omittingEmptySubsequences: false)
            guard parts.count == 2, parts[0] == "127.0.0.1", let port = UInt16(parts[1]),
                  let agentID, (tokenFile == nil) != (oauthFile == nil), oauthFile == nil || origin != nil else { usageError() }
            do {
                let transport = try StreamableHTTPTransport(store: store, agentID: agentID, port: port,
                                                           tokenFile: tokenFile, origin: origin, oauthFile: oauthFile)
                defer { transport.stop() }
                for try await bound in transport.listen() {
                    writeStderr("ballast-mcp: private endpoint ready on 127.0.0.1:\(bound)/mcp\n")
                }
            } catch {
                writeStderr("ballast-mcp: check the listener port, credential and HTTPS origin\n")
                exit(1)
            }
        } else {
            guard let agentID, origin == nil, tokenFile == nil, oauthFile == nil else { usageError() }
            let server = MCPWorker(store: store, agentID: agentID)
            writeStderr("ballast-mcp: stdio ready\n")
            await runStdioLoop(server: server)
        }
    }

    private static func usageError() -> Never {
        writeStderr("ballast-mcp: invalid option combination (try --help)\n")
        exit(2)
    }

    private static func runStdioLoop(server: MCPWorker) async {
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

    private static func printUsage() {
        print("""
        Usage: ballast-mcp --agent-id <id> [options]

        Local MCP client for the paired Ballast menu-bar app.

        Options:
          --agent-id <id>     Required phone-authorized identity for this server
          --issue-token <file>  Create a private local credential for --agent-id and exit
          --http 127.0.0.1:<port>  Phone-authorized HTTP. Requires a fixed agent ID and credential
          --token-file <file>  Current credential for this worker (mode 0600)
          --oauth-file <file>  Private OAuth binding, instead of --token-file (requires --origin)
          --origin <origin>    Pin the Tailscale Serve HTTPS origin (default direct loopback)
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

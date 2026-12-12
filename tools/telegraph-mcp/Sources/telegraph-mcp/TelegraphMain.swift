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
        var agentID = "local"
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
                      args[idx].wholeMatch(of: /[a-zA-Z0-9._-]{1,64}/) != nil else {
                    writeStderr("telegraph-mcp: --agent-id requires 1–64 letters, digits, dots, hyphens or underscores\n")
                    exit(2)
                }
                agentID = args[idx]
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
                writeStderr("telegraph-mcp: unknown argument '\(args[idx])' (try --help)\n")
                exit(2)
            }
            idx += 1
        }

        let containerURL = resolveContainerURL(overridePath: containerOverride)
        let store = CoordinatedContainerFileStore(rootURL: containerURL)
        let nudge: (any CloudKitPushCoordinating)? = enableCloudKitNudge ? LiveCloudKitPushCoordinator() : nil
        let server = TelegraphMCPServer(store: store, cloudKitNudge: nudge, agentID: agentID)

        if let httpBind {
            let parts = httpBind.split(separator: ":")
            guard parts.count == 2, let port = UInt16(parts[1]) else {
                writeStderr("telegraph-mcp: invalid --http address '\(httpBind)' (expected host:port)\n")
                exit(2)
            }
            let host = String(parts[0])
            let transport = StreamableHTTPTransport(server: server, host: host, port: port)
            do {
                try transport.start()
                writeStderr("telegraph-mcp: Streamable HTTP listening on http://\(host):\(port)/mcp (container: \(containerURL.path))\n")
                try await Task.sleep(nanoseconds: UInt64.max)
            } catch {
                writeStderr("telegraph-mcp: HTTP transport error: \(error.localizedDescription)\n")
                exit(1)
            }
        } else {
            writeStderr("telegraph-mcp: stdio MCP ready (container: \(containerURL.path))\n")
            await runStdioLoop(server: server)
        }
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
        Usage: telegraph-mcp [options]

        Local Mac MCP server bridging Bulkhead Ballast's private iCloud container to AI agents.

        Options:
          --container <dir>   Override iCloud container Documents directory (or set TELEGRAPH_CONTAINER_DIR)
          --agent-id <id>     Fixed planning identity for this server (default local)
          --http <host:port>  Run Streamable HTTP mode instead of stdio (e.g. 127.0.0.1:8787)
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

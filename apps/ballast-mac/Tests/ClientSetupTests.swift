// ClientSetupTests — Stub client executables and a disposable home exercise setup without live accounts.
// INVARIANT: Unknown registrations and conflicting skill directories survive unchanged.
// WHY: A missing or failing CLI must not make the Mac claim an agent is connected.

import Foundation
import Testing
@testable import BallastMac

private struct SetupFixture {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent("Ballast tests " + UUID().uuidString)
    var worker: URL { home.appendingPathComponent("Ballast.app/Contents/MacOS/ballast-mcp") }
    var resources: URL { home.appendingPathComponent("Ballast.app/Contents/Resources/AgentSkills/ballast") }
    var registry: ClientSetup.Registry { .init(home: home, paths: [home], worker: worker) }
    var skills: ClientSetup.Skills { .init(home: home, source: resources) }

    func put(_ text: String, at url: URL, executable: Bool = false) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        if executable { try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path) }
    }

    func prepare() throws {
        try put("#!/bin/sh\nexit 1\n", at: worker, executable: true)
        try put("Ballast", at: resources.appendingPathComponent("SKILL.md"))
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".codex"), withIntermediateDirectories: true)
        for client in ClientSetup.Client.allCases {
            try put(#"""
            #!/bin/sh
            set -eu
            test "$1" = mcp && test "$3" = ballast || exit 3
            case "${0##*/}" in
              codex) store="$CODEX_HOME/only-this-test" ;;
              agy) store="$HOME/.gemini/config/mcp_config.json" ;;
            esac
            case "$2" in
              get)
                test "$4" = --json || exit 3
                if test -f "$store"; then cat "$store"; else
                  echo "Error: No MCP server named 'ballast' found." >&2
                  exit 1
                fi ;;
              add)
                test "$4" = -- && test "$6" = --agent-id && test "$#" = 7 && ! test -f "$store" || exit 3
                mkdir -p "$(dirname "$store")"
                case "${0##*/}" in
                  codex) printf '{"name":"ballast","enabled":true,"transport":{"type":"stdio","command":"%s","args":["--agent-id","%s"],"env_vars":[]}}' "$5" "$7" > "$store" ;;
                  agy) printf '{"mcpServers":{"ballast":{"command":"%s","args":["--agent-id","%s"],"disabled":false}}}' "$5" "$7" > "$store" ;;
                esac ;;
              remove) rm "$store" ;;
              *) exit 3 ;;
            esac
            """#, at: home.appendingPathComponent(client.id), executable: true)
        }
    }

    func clean() { try? FileManager.default.removeItem(at: home) }
}

struct ClientSetupTests {
    @Test func registerAndRemoveOnlyTheBundledWorker() async throws {
        let files = SetupFixture()
        defer { files.clean() }
        let setup = files.registry
        #expect(await setup.status(.codex) == .absent)
        try files.prepare()
        for client in ClientSetup.Client.allCases {
            #expect(await setup.status(client) == .available)
            await #expect(throws: ClientSetup.Failure.unavailable) {
                try await setup.connect(client, agentID: "agent with spaces")
            }
            try await setup.connect(client, agentID: "coach")
            try await setup.connect(client, agentID: "coach")
            #expect(await setup.status(client) == .installed("coach"))
            await #expect(throws: ClientSetup.Failure.conflict) {
                try await setup.connect(client, agentID: "different")
            }
            try await setup.disconnect(client)
            try await setup.disconnect(client)
            #expect(await setup.status(client) == .available)
        }
    }

    @Test func preserveForeignOrCustomizedServers() async throws {
        let files = SetupFixture()
        defer { files.clean() }
        try files.prepare()
        let setup = files.registry
        for client in ClientSetup.Client.allCases {
            let path = client == .codex ? ".codex/only-this-test" : ".gemini/config/mcp_config.json"
            let config = files.home.appendingPathComponent(path)
            try files.put("{}", at: config)
            #expect(await setup.status(client) == .conflict)
            let data = client == .codex
                ? #"{"name":"ballast","enabled":true,"transport":{"type":"stdio","command":"/other","args":["--agent-id","a"],"env_vars":[]}}"#
                : #"{"mcpServers":{"ballast":{"command":"\#(files.worker.path)","args":["--agent-id","a"],"disabled":true}}}"#
            try files.put(data, at: config)
            #expect(await setup.status(client) == .conflict)
            await #expect(throws: ClientSetup.Failure.conflict) { try await setup.disconnect(client) }
            await #expect(throws: ClientSetup.Failure.conflict) { try await setup.connect(client, agentID: "a") }
            #expect(try String(contentsOf: config, encoding: .utf8) == data)
        }
    }

    @Test func globalSkillsAreIdempotentAndPreserveExistingFiles() throws {
        let files = SetupFixture()
        defer { files.clean() }
        try files.prepare()
        let custom = files.home.appendingPathComponent(".gemini/config/skills/ballast")
        try files.put("custom", at: custom)
        #expect(throws: ClientSetup.Failure.skillConflict) { try files.skills.install() }
        #expect(try String(contentsOf: custom, encoding: .utf8) == "custom")
        #expect(!FileManager.default.fileExists(atPath: files.home.appendingPathComponent(".agents/skills/ballast").path))
        try FileManager.default.removeItem(at: custom)
        try files.skills.install()
        try files.skills.install()
        #expect(files.skills.installed)
        #expect(try String(contentsOf: custom.appendingPathComponent("SKILL.md"), encoding: .utf8) == "Ballast")
    }
}

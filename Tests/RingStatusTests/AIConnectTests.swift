import Foundation
import Testing
@testable import RingStatus

private let app = "/Applications/RingStatus.app/Contents/MacOS/RingStatus"

@Suite struct CodexConfigTests {
    let other = "model = \"gpt-5\"\n\n[mcp_servers.other]\ncommand = \"x\"\n"

    @Test func aServerThatOnlyMentionsRingStatusIsNotOurs() {
        let table = "[mcp_servers.ringstatus]\n"
        #expect(!AIConnect.hasServer(in: table + "command = \"/opt/proxy\" # was \"/Applications/RingStatus.app/Contents/MacOS/RingStatus\"\n"))
        #expect(AIConnect.hasServer(in: table + "command = '/Applications/RingStatus.app/Contents/MacOS/RingStatus' # mine\n"))
    }

    @Test func addsAndRemovesOnlyItsOwnTable() {
        let added = AIConnect.removingServer(from: other) + "\n\n" + AIConnect.serverBlock(executable: "/Applications/RingStatus.app/Contents/MacOS/RingStatus")
        #expect(AIConnect.hasServer(in: added))
        let removed = AIConnect.removingServer(from: added + "\n[mcp_servers.ringstatus.tools.get_ring_status]\napproval = \"auto\"\n\n[later]\nkey = 1\n")
        #expect(!AIConnect.hasServer(in: removed))
        #expect(removed.contains("[mcp_servers.other]\ncommand = \"x\""))
        #expect(removed.contains("[later]\nkey = 1"))
        #expect(!removed.contains("approval"))
    }

    @Test(arguments: ["[mcp_servers.ringstatus] # local", "[mcp_servers.\"ringstatus\"]", "[ mcp_servers . 'ringstatus' ]", "[mcp_servers.ringstatus]\r"])
    func readsEveryHeaderSpelling(header: String) {
        let config = other + "\n\(header)\ncommand = \"\(app)\"\n"
        #expect(AIConnect.hasServer(in: config))
        #expect(AIConnect.removingServer(from: config) == other)
    }

    @Test func ignoresHeadersInsideMultilineValues() {
        let config = """
        notes = \"""
        Example \\\""" still open
        [mcp_servers.ringstatus]
        command = "z"
        \"""
        raw = \'\'\'
        [mcp_servers.ringstatus]
        \'\'\'
        list = [
          ["a # b"], # note ]
        [mcp_servers.ringstatus]
        ]
        after = 1

        """
        #expect(!AIConnect.hasServer(in: config))
        #expect(AIConnect.removingServer(from: config) == config)
        let connected = config + "\n" + AIConnect.serverBlock(executable: app)
        #expect(AIConnect.hasServer(in: connected))
        #expect(AIConnect.removingServer(from: connected) == config)
    }

    @Test func turnedOffIsNotConnected() {
        #expect(!AIConnect.hasServer(in: "[mcp_servers.ringstatus]\ncommand = \"\(app)\"\nenabled = false # off\n"))
        #expect(AIConnect.hasServer(in: "[mcp_servers.ringstatus]\ncommand = \"\(app)\"\nenabled = true\n\n[mcp_servers.other]\nenabled = false\n"))
    }

    @Test func leavesSimilarNamesAlone() {
        let config = "[mcp_servers.ringstatus-old]\ncommand = \"y\"\n"
        #expect(!AIConnect.hasServer(in: config))
        #expect(AIConnect.removingServer(from: config) == config)
    }
}

@Suite struct MCPServerTests {
    @Test func initializeEchoesKnownVersion() {
        let reply = MCPServer.respond(to: ["jsonrpc": "2.0", "id": 1, "method": "initialize", "params": ["protocolVersion": "2025-06-18"]])
        let result = reply?["result"] as? [String: Any]
        #expect(result?["protocolVersion"] as? String == "2025-06-18")
    }

    @Test func notificationsGetNoReply() {
        #expect(MCPServer.respond(to: ["jsonrpc": "2.0", "method": "notifications/initialized"]) == nil)
    }

    @Test func listsTheTools() {
        let reply = MCPServer.respond(to: ["jsonrpc": "2.0", "id": 2, "method": "tools/list"])
        let tools = (reply?["result"] as? [String: Any])?["tools"] as? [[String: Any]]
        #expect(tools?.compactMap { $0["name"] as? String } == ["get_ring_status", "get_ring_history", "get_ring_day"])
        #expect(MCPServer.instructions.count < 2000)
    }

    @Test func disconnectedClientGetsNoData() {
        var read = false
        let reply = MCPServer.respond(to: ["id": 4, "method": "tools/call", "params": ["name": "get_ring_history"]],
                                      isConnected: { false }, history: { read = true; return nil })
        #expect((reply?["result"] as? [String: Any])?["isError"] as? Bool == true)
        #expect(!read)
    }

    @Test func unknownMethodIsAnError() {
        let reply = MCPServer.respond(to: ["jsonrpc": "2.0", "id": 3, "method": "server/discover"])
        #expect((reply?["error"] as? [String: Any])?["code"] as? Int == -32601)
    }
}

@Suite struct ClaudeExtensionTests {
    @MainActor @Test func packageHasManifestLauncherAndIcon() throws {
        let icon = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "../../Art/AppIcon.icns").standardizedFileURL
        let package = try AIConnect.makeClaudeExtension(icon: icon)
        let folder = FileManager.default.temporaryDirectory.appending(path: "mcpb-test-\(UUID().uuidString)")
        let unzip = Process()
        unzip.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        unzip.arguments = ["-x", "-k", package.path, folder.path]
        try unzip.run()
        unzip.waitUntilExit()
        let manifest = try JSONSerialization.jsonObject(with: Data(contentsOf: folder.appending(path: "manifest.json"))) as? [String: Any]
        #expect(manifest?["name"] as? String == "ringstatus")
        #expect(FileManager.default.fileExists(atPath: folder.appending(path: "server/ringstatus-mcp").path))
        #expect(manifest?["icon"] as? String == "icon.png")
        #expect(FileManager.default.fileExists(atPath: folder.appending(path: "icon.png").path))
        if let keep = ProcessInfo.processInfo.environment["MCPB_TEST_OUT"] {
            try FileManager.default.copyItem(at: folder, to: URL(fileURLWithPath: keep))
        }
    }
}

@Suite struct CodexConfigFileTests {
    let folder = FileManager.default.temporaryDirectory.appending(path: "codex-config-\(UUID().uuidString)")

    init() throws { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }

    @Test func keepsPermissionsAndSymlink() throws {
        let target = folder.appending(path: "real.toml")
        let link = folder.appending(path: "config.toml")
        try "model = \"x\"\n".write(to: target, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        try AIConnect.updateCodexConfig(link, connected: true, executable: app)
        #expect(AIConnect.hasServer(in: try String(contentsOf: target, encoding: .utf8)))
        #expect((try FileManager.default.attributesOfItem(atPath: target.path)[.posixPermissions] as? Int) == 0o600)
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: link.path)) != nil)
        try AIConnect.updateCodexConfig(link, connected: false)
        #expect(try String(contentsOf: target, encoding: .utf8) == "model = \"x\"\n")
    }

    @Test func createsAMissingConfig() throws {
        let config = folder.appending(path: "new/config.toml")
        try AIConnect.updateCodexConfig(config, connected: true, executable: app)
        #expect(AIConnect.hasServer(in: try String(contentsOf: config, encoding: .utf8)))
    }

    @Test func leavesConfigsItCannotEditUntouched() throws {
        let config = folder.appending(path: "config.toml")
        for data in [Data([0x61, 0xFF, 0xFE]), Data("[mcp_servers]\nringstatus = { command = \"x\" }\n".utf8), Data("mcp_servers = {}\n".utf8),
                     Data("[mcp_servers.ringstatus]\ncommand = \"/usr/local/bin/other\"\n".utf8)] {
            try data.write(to: config)
            #expect(throws: (any Error).self) { try AIConnect.updateCodexConfig(config, connected: true) }
            #expect(try Data(contentsOf: config) == data)
        }
    }
}

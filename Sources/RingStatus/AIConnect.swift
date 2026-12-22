import AppKit
import Foundation
import Observation

/// What Claude and ChatGPT read through `RingStatus --mcp`: the panel's numbers, saved after each refresh.
struct RingData: Codable, Equatable {
    struct Day: Codable, Equatable {
        let day: String
        let readiness: Int?
        let sleep: Int?
        let activity: Int?
    }

    struct Battery: Codable, Equatable {
        let percent: Int
        let charging: Bool
    }

    let updatedAt: Date
    /// Oldest first, today last.
    let last7Days: [Day]
    let lastNightSleepMinutes: Int?
    let restingHeartRate: Int?
    let highStressMinutesToday: Int?
    let stressSummaryToday: String?
    let stepsToday: Int?
    let activeCaloriesGoalPercentToday: Int?
    let ringBattery: Battery?

    init(_ snapshot: Snapshot, updatedAt: Date) {
        self.updatedAt = updatedAt
        last7Days = snapshot.week.map { Day(day: RingHistory.day($0.day), readiness: $0.readiness, sleep: $0.sleep, activity: $0.activity) }
        lastNightSleepMinutes = snapshot.today.sleepDuration.map { Int($0 / 60) }
        restingHeartRate = snapshot.today.restingHeartRate
        highStressMinutesToday = snapshot.stress.map { $0.highSeconds / 60 }
        stressSummaryToday = snapshot.stress?.summary
        stepsToday = snapshot.today.steps
        activeCaloriesGoalPercentToday = snapshot.today.moveGoal.map { Int(($0 * 100).rounded()) }
        ringBattery = snapshot.battery.map { Battery(percent: $0.level, charging: $0.isCharging) }
    }

    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }()

    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
}

/// Connects Ring Status to Claude Desktop (a one-click `.mcpb` install) and ChatGPT (its MCP config, shared with Codex).
@MainActor
@Observable
final class AIConnect {
    static let shared = AIConnect()

    private static let claudeBundleID = "com.anthropic.claudefordesktop"
    /// The ChatGPT app shares its MCP servers with Codex, in ~/.codex/config.toml.
    private static let chatGPTBundleID = "com.openai.codex"
    nonisolated private static let home = FileManager.default.homeDirectoryForCurrentUser

    nonisolated static let dataFile = TestHooks.dataFile.map { URL(fileURLWithPath: $0) }
        ?? home.appending(path: "Library/Application Support/RingStatus/ring-data.json")
    nonisolated private static let codexConfig = TestHooks.codexConfig.map { URL(fileURLWithPath: $0) }
        ?? home.appending(path: ".codex/config.toml")
    nonisolated private static let claudeExtensions = home.appending(path: "Library/Application Support/Claude/Claude Extensions")
    nonisolated private static let claudeExtensionSettings = home.appending(path: "Library/Application Support/Claude/Claude Extensions Settings")

    private(set) var hasClaude = false
    private(set) var hasChatGPT = false
    private(set) var isClaudeConnected = false
    private(set) var isChatGPTConnected = false
    /// Run from a DMG or Downloads, macOS moves the app to a random path that's gone after quitting.
    let isTranslocated = executablePath.contains("/AppTranslocation/")
    private var claudeInstall: Task<Void, Never>?

    /// The data files exist only while an app is connected, so no health data sits on disk unasked.
    var isEnabled: Bool { isClaudeConnected || isChatGPTConnected }

    func reload() {
        let workspace = NSWorkspace.shared
        hasClaude = workspace.urlForApplication(withBundleIdentifier: Self.claudeBundleID) != nil
        hasChatGPT = workspace.urlForApplication(withBundleIdentifier: Self.chatGPTBundleID) != nil
        isClaudeConnected = hasClaude && Self.claudeHasExtension()
        isChatGPTConnected = hasChatGPT && Self.chatGPTHasServer()
        if !isEnabled {
            OuraStore.shared.cancelHistory()
            Self.deleteData()
        }
    }

    func connectClaude() {
        guard let claude = NSWorkspace.shared.urlForApplication(withBundleIdentifier: Self.claudeBundleID) else { return }
        do {
            let package = try Self.makeClaudeExtension()
            NSWorkspace.shared.open([package], withApplicationAt: claude, configuration: NSWorkspace.OpenConfiguration())
            saveOnceClaudeInstalls()
        } catch {
            NSLog("RingStatus Claude extension failed: %@", String(describing: error))
            Self.alert("Couldn’t prepare the Claude extension.")
        }
    }

    /// Claude doesn't say when the user presses Install, so the data is saved once the extension appears.
    private func saveOnceClaudeInstalls() {
        claudeInstall?.cancel()
        claudeInstall = Task {
            for _ in 0..<450 {
                try? await Task.sleep(for: .seconds(2))
                if Task.isCancelled { return }
                if Self.claudeHasExtension() { return saveCurrent() }
            }
        }
    }

    func explainClaudeRemoval() {
        let alert = NSAlert()
        alert.messageText = "Claude is connected"
        alert.informativeText = "To disconnect it, remove Ring Status in Claude › Settings › Extensions."
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Open Claude")
        NSApp.activate()
        guard alert.runModal() == .alertSecondButtonReturn,
              let claude = NSWorkspace.shared.urlForApplication(withBundleIdentifier: Self.claudeBundleID)
        else { return }
        NSWorkspace.shared.openApplication(at: claude, configuration: NSWorkspace.OpenConfiguration())
    }

    func setChatGPT(_ connected: Bool) {
        do {
            try Self.updateCodexConfig(Self.codexConfig, connected: connected)
        } catch {
            NSLog("RingStatus ChatGPT config failed: %@", String(describing: error))
            Self.alert("Couldn’t update ChatGPT’s settings.")
        }
        saveCurrent()
    }

    func connectChatGPT() async {
        setChatGPT(true)
        guard isChatGPTConnected else { return }
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: Self.chatGPTBundleID).first
        let alert = NSAlert()
        alert.messageText = "ChatGPT is connected"
        alert.informativeText = running == nil
            ? "Ask it about your sleep, readiness or workouts."
            : "Restart ChatGPT, then ask it about your sleep, readiness or workouts."
        alert.addButton(withTitle: running == nil ? "Open ChatGPT" : "Restart ChatGPT")
        alert.addButton(withTitle: "Later")
        NSApp.activate()
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        running?.terminate()
        // ChatGPT may ask to finish something first; it is never forced to quit.
        for _ in 0..<60 where running?.isTerminated == false { try? await Task.sleep(for: .milliseconds(500)) }
        guard running?.isTerminated != false,
              let chatGPT = NSWorkspace.shared.urlForApplication(withBundleIdentifier: Self.chatGPTBundleID)
        else { return }
        _ = try? await NSWorkspace.shared.openApplication(at: chatGPT, configuration: NSWorkspace.OpenConfiguration())
    }

    private func saveCurrent() {
        save(OuraStore.shared.snapshot, updatedAt: OuraStore.shared.updatedAt)
        OuraStore.shared.saveHistory()
    }

    /// Called after every refresh and on connect; the file is what the MCP server reads.
    func save(_ snapshot: Snapshot?, updatedAt: Date?) {
        reload()
        guard isEnabled else { return }
        guard let snapshot, let updatedAt else { return Self.deleteData() }
        do {
            try Self.write(RingData.encoder.encode(RingData(snapshot, updatedAt: updatedAt)), to: Self.dataFile)
        } catch {
            NSLog("RingStatus couldn’t save ring data: %@", String(describing: error))
        }
    }

    nonisolated static func write(_ data: Data, to file: URL, permissions: Any = 0o600) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: permissions], ofItemAtPath: file.path)
    }

    /// Who started an MCP server, so one keeps getting data only while its own app is connected.
    enum Client: String {
        case claude, chatgpt

        var isConnected: Bool {
            switch self {
            case .claude: AIConnect.claudeHasExtension()
            case .chatgpt: AIConnect.chatGPTHasServer()
            }
        }
    }

    nonisolated private static func chatGPTHasServer() -> Bool {
        (try? String(contentsOf: codexConfig, encoding: .utf8)).map(hasServer) == true
    }

    nonisolated private static func claudeHasExtension() -> Bool {
        let folders = (try? FileManager.default.contentsOfDirectory(at: claudeExtensions, includingPropertiesForKeys: nil)) ?? []
        return folders.contains { folder in
            func json(_ file: URL) -> [String: Any]? {
                (try? Data(contentsOf: file)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            }
            guard json(folder.appending(path: "manifest.json"))?["name"] as? String == "ringstatus" else { return false }
            return json(claudeExtensionSettings.appending(path: "\(folder.lastPathComponent).json"))?["isEnabled"] as? Bool != false
        }
    }

    static func alert(_ text: String) {
        let alert = NSAlert()
        alert.messageText = text
        alert.runModal()
    }

    nonisolated static func deleteData() {
        // Unlike removeItem, never deletes a folder.
        unlink(dataFile.path)
        unlink(RingHistory.file.path)
    }

    /// The app may have been closed at midnight, so this goes by the files themselves.
    nonisolated static func deleteDataFromAnotherDay() {
        for file in [dataFile, RingHistory.file] {
            guard let saved = try? FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date,
                  !Calendar.current.isDateInToday(saved) else { continue }
            unlink(file.path)
        }
    }

    nonisolated static var executablePath: String { Bundle.main.executableURL!.path }

    // MARK: Claude Desktop

    /// A `.mcpb` package whose server is this app's own executable, wherever the app is installed.
    static func makeClaudeExtension(icon: URL? = Bundle.main.url(forResource: "AppIcon", withExtension: "icns")) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "RingStatus-mcpb-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let server = folder.appending(path: "server")
        try FileManager.default.createDirectory(at: server, withIntermediateDirectories: true)
        let launcher = "#!/bin/sh\nexec '\(executablePath.replacingOccurrences(of: "'", with: "'\\''"))' --mcp \(Client.claude.rawValue)\n"
        try launcher.write(to: server.appending(path: "ringstatus-mcp"), atomically: true, encoding: .utf8)
        var manifest: [String: Any] = [
            "manifest_version": "0.3",
            "name": "ringstatus",
            "display_name": "Ring Status",
            "version": MCPServer.appVersion,
            "description": "Your Oura sleep, readiness, activity, stress and ring battery, today and over the last 90 days.",
            "long_description": "Read-only. Reads only what Ring Status saves on your Mac, and gives it to Claude when you ask about your ring data. It doesn’t use the network or change anything on your Mac.",
            "author": ["name": "Ring Status", "url": "https://ringstatus.app"],
            "homepage": "https://ringstatus.app",
            "privacy_policies": ["https://ringstatus.app/privacy/"],
            "server": [
                "type": "binary",
                "entry_point": "server/ringstatus-mcp",
                "mcp_config": ["command": "/bin/sh", "args": ["${__dirname}/server/ringstatus-mcp"]],
            ],
            "tools": MCPServer.tools.map { ["name": $0.name, "description": $0.description] },
            "compatibility": ["platforms": ["darwin"]],
        ]
        if let icon {
            try run("/usr/bin/sips", ["-s", "format", "png", "-Z", "512", icon.path, "--out", folder.appending(path: "icon.png").path])
            manifest["icon"] = "icon.png"
        }
        let json = try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try json.write(to: folder.appending(path: "manifest.json"))

        let package = FileManager.default.temporaryDirectory.appending(path: "RingStatus.mcpb")
        try? FileManager.default.removeItem(at: package)
        try run("/usr/bin/ditto", ["-c", "-k", folder.path, package.path])
        return package
    }

    private static func run(_ tool: String, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw CocoaError(.fileWriteUnknown) }
    }

    // MARK: ChatGPT (Codex config)

    nonisolated private static let server = ["mcp_servers", "ringstatus"]

    /// Writes through a symlinked config and keeps its permissions; it can hold other servers' tokens.
    nonisolated static func updateCodexConfig(_ file: URL, connected: Bool, executable: String = executablePath) throws {
        let config = file.resolvingSymlinksInPath()
        let exists = FileManager.default.fileExists(atPath: config.path)
        let permissions = exists ? try FileManager.default.attributesOfItem(atPath: config.path)[.posixPermissions] ?? 0o600 : 0o600
        let current = exists ? try String(contentsOf: config, encoding: .utf8) : ""
        // An inline definition can't be edited line by line, and a second one would break the whole config.
        // Someone else's server under the same name isn't ours to replace.
        guard !hasInlineServer(in: current), !hasForeignServer(in: current) else { throw CocoaError(.fileWriteUnknown) }
        var updated = removingServer(from: current)
        if connected {
            if !updated.isEmpty && !updated.hasSuffix("\n") { updated += "\n" }
            if !updated.isEmpty { updated += "\n" }
            updated += serverBlock(executable: executable)
        }
        try write(Data(updated.utf8), to: config, permissions: permissions)
    }

    /// Whether the config has this app's server and doesn't turn it off.
    nonisolated static func hasServer(in config: String) -> Bool {
        let lines = tomlLines(config).filter { $0.table == server }
        return lines.contains(where: launchesRingStatus) && !lines.contains { $0.key == ["enabled"] && $0.value.hasPrefix("false") }
    }

    nonisolated private static func hasForeignServer(in config: String) -> Bool {
        let lines = tomlLines(config).filter { $0.table == server }
        return !lines.isEmpty && !lines.contains(where: launchesRingStatus)
    }

    nonisolated private static func launchesRingStatus(_ line: TOMLLine) -> Bool {
        guard line.key == ["command"], let quote = line.value.first, quote == "\"" || quote == "'" else { return false }
        return line.value.dropFirst().prefix { $0 != quote }.hasSuffix("/MacOS/RingStatus")
    }

    nonisolated static func serverBlock(executable: String) -> String {
        let escaped = executable.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        return "[mcp_servers.ringstatus]\ncommand = \"\(escaped)\"\nargs = [\"--mcp\", \"\(Client.chatgpt.rawValue)\"]\n"
    }

    /// Drops the `ringstatus` table and its subtables, keeping every other line as it was.
    nonisolated static func removingServer(from config: String) -> String {
        var result = tomlLines(config).filter { !$0.table.starts(with: server) }.map(\.text).joined(separator: "\n")
        while result.hasSuffix("\n\n") { result.removeLast() }
        return result
    }

    /// `mcp_servers = { … }`, or `ringstatus = { … }` or `ringstatus.command = …` outside its own table.
    nonisolated static func hasInlineServer(in config: String) -> Bool {
        tomlLines(config).contains { line in
            guard let key = line.key, !line.table.starts(with: server) else { return false }
            let path = line.table + key
            return path == ["mcp_servers"] || path.starts(with: server)
        }
    }

    private struct TOMLLine {
        let text: String
        /// The table the line belongs to; a header belongs to the table it opens.
        let table: [String]
        var key: [String]?
        var value = ""
    }

    /// Follows a value over several lines, where a line that looks like a header or a key isn't one.
    private struct OpenTOMLValue {
        private var quotes: String?
        private var depth = 0
        var continues: Bool { quotes != nil || depth > 0 }

        mutating func read(_ line: Substring) {
            var rest = line
            while let first = rest.first {
                if let quotes {
                    if first == "\\", quotes == "\"\"\"" { rest = rest.dropFirst(2) }
                    else if rest.hasPrefix(quotes) { rest = rest.dropFirst(3); self.quotes = nil }
                    else { rest = rest.dropFirst() }
                } else if rest.hasPrefix("\"\"\"") || rest.hasPrefix("\'\'\'") {
                    quotes = String(rest.prefix(3))
                    rest = rest.dropFirst(3)
                } else if first == "\"" || first == "'" {
                    rest = rest.dropFirst()
                    while let next = rest.first, next != first { rest = rest.dropFirst(next == "\\" && first == "\"" ? 2 : 1) }
                    rest = rest.dropFirst()
                } else if first == "#" {
                    return
                } else {
                    if first == "[" || first == "{" { depth += 1 }
                    if first == "]" || first == "}" { depth -= 1 }
                    rest = rest.dropFirst()
                }
            }
        }
    }

    /// Just enough TOML to find tables and keys.
    nonisolated private static func tomlLines(_ config: String) -> [TOMLLine] {
        var table: [String] = []
        var open = OpenTOMLValue()
        // By scalar, because Swift treats a Windows line ending as one character.
        return config.unicodeScalars.split(separator: "\n", omittingEmptySubsequences: false).map { scalars in
            let text = String(scalars)
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if open.continues {
                open.read(trimmed[...])
                return TOMLLine(text: text, table: table)
            }
            if trimmed.hasPrefix("[") {
                table = keyPath(trimmed.drop { $0 == "[" })?.path ?? []
                return TOMLLine(text: text, table: table)
            }
            guard let (key, rest) = keyPath(trimmed[...]), rest.first == "=" else { return TOMLLine(text: text, table: table) }
            open.read(rest.dropFirst())
            return TOMLLine(text: text, table: table, key: key, value: rest.dropFirst().trimmingCharacters(in: .whitespaces))
        }
    }

    /// A dotted key such as `mcp_servers."ringstatus"`, and what follows it.
    nonisolated private static func keyPath(_ text: Substring) -> (path: [String], rest: Substring)? {
        var rest = text
        var path: [String] = []
        while true {
            rest = rest.drop(while: \.isWhitespace)
            guard let first = rest.first else { return nil }
            if first == "\"" || first == "'" {
                let quoted = rest.dropFirst()
                guard let end = quoted.firstIndex(of: first) else { return nil }
                path.append(String(quoted[..<end]))
                rest = quoted[end...].dropFirst()
            } else {
                let bare = rest.prefix { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
                guard !bare.isEmpty else { return nil }
                path.append(String(bare))
                rest = rest[bare.endIndex...]
            }
            rest = rest.drop(while: \.isWhitespace)
            guard rest.first == "." else { return (path, rest) }
            rest = rest.dropFirst()
        }
    }
}

/// `RingStatus --mcp`: a read-only MCP server over stdio (newline-delimited JSON-RPC) that serves the saved ring data.
/// It never touches the network or the keychain; the running app keeps the data current.
enum MCPServer {
    struct Tool {
        let name: String
        let title: String
        let description: String
        /// Argument name → description. Every argument is a day.
        var arguments: [String: String] = [:]
        var required: [String] = []
    }

    static let instructions = """
        The user's own Oura ring data, read from the Ring Status app on this Mac: sleep, readiness, activity, stress, heart rate, HRV, workouts, tags and ring battery. Read-only.
        Start with get_ring_status for today and last night, or get_ring_history for trends and comparisons. Use get_ring_day to explain one day, such as why a score was low.
        Scores and their contributors run from 0 to 100, higher is better. A night belongs to the day the user woke up. A missing field means Oura has no value, not zero; today's sleep appears after the ring syncs with the Oura app on the phone, and never if the ring didn't measure the night.
        If workouts, tags or daytime heart rate are missing on every day, the user may have signed in before the app asked for them; signing out and in again in Ring Status adds them.
        """

    static let tools = [
        Tool(name: "get_ring_status", title: "Ring status today",
             description: "How the user is doing today: last night's sleep length, resting heart rate, stress, steps and ring battery, with readiness, sleep and activity scores for the last 7 days."),
        Tool(name: "get_ring_history", title: "Ring history",
             description: "One short row per day for trends, averages and comparisons: scores, sleep length, deep and REM sleep, efficiency, bedtimes in local time, heart rate, HRV and breathing during sleep, blood oxygen, temperature deviation, steps, stress, workouts and the user's tags. Goes back 90 days; without dates it returns the last 14 days. For the details of one day, pass its day to get_ring_day.",
             arguments: ["start_date": "First day, YYYY-MM-DD.", "end_date": "Last day, included, YYYY-MM-DD. Today if left out."]),
        Tool(name: "get_ring_day", title: "One day in detail",
             description: "Everything saved about one day from the last 90, to explain a score or a night: what raised or lowered each score, every sleep and nap with its stages, efficiency, breathing, heart rate and HRV through the night, activity by intensity, calories, stress, blood oxygen, workouts, breathing and meditation sessions, tags with comments, and heart rate through the day. average_bpm_15_min has 96 values, one per 15 minutes from midnight local time, null where there is none. In sleep_phase_5_min each character is 5 minutes: 1 deep, 2 light, 3 REM, 4 awake. In class_5_min, from 4 AM: 0 not worn, 1 rest, 2 inactive, 3 low, 4 medium, 5 high activity.",
             arguments: ["day": "The day, YYYY-MM-DD. For a night, the day the user woke up."], required: ["day"]),
    ]
    private static let protocolVersions = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]
    /// The app refreshes every 10 minutes; older data means it isn't running.
    private static let staleAfter: TimeInterval = 30 * 60

    static func run(for client: AIConnect.Client?) -> Never {
        while let line = readLine() {
            // Without a pool, every reply's temporary objects would stay until the assistant quits.
            autoreleasepool { answer(line, for: client) }
        }
        exit(0)
    }

    private static func answer(_ line: String, for client: AIConnect.Client?) {
        if line.trimmingCharacters(in: .whitespaces).isEmpty { return }
        guard let data = line.data(using: .utf8),
              let message = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            send(["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32700, "message": "Parse error"]])
            return
        }
        if let response = respond(to: message, isConnected: { client?.isConnected != false }) { send(response) }
    }

    /// The reply to one JSON-RPC message; nil for notifications.
    static func respond(to message: [String: Any], now: Date = .now, isConnected: () -> Bool = { true }, history: () -> RingHistory.Saved? = RingHistory.load) -> [String: Any]? {
        guard let id = message["id"], let method = message["method"] as? String else { return nil }
        let params = message["params"] as? [String: Any] ?? [:]
        func result(_ value: [String: Any]) -> [String: Any] { ["jsonrpc": "2.0", "id": id, "result": value] }
        switch method {
        case "initialize":
            let requested = params["protocolVersion"] as? String ?? ""
            return result([
                "protocolVersion": protocolVersions.contains(requested) ? requested : protocolVersions[0],
                "capabilities": ["tools": [:]],
                "serverInfo": ["name": "ringstatus", "title": "Ring Status", "version": appVersion],
                "instructions": instructions,
            ])
        case "ping":
            return result([:])
        case "tools/list":
            return result(["tools": tools.map { tool in [
                "name": tool.name,
                "title": tool.title,
                "description": tool.description,
                "inputSchema": [
                    "type": "object",
                    "properties": tool.arguments.mapValues { ["type": "string", "description": $0] },
                    "required": tool.required,
                    "additionalProperties": false,
                ],
                "annotations": ["readOnlyHint": true, "openWorldHint": false],
            ] }])
        case "tools/call":
            guard let tool = tools.first(where: { $0.name == params["name"] as? String }) else {
                return ["jsonrpc": "2.0", "id": id, "error": ["code": -32602, "message": "Unknown tool"]]
            }
            guard isConnected() else {
                return result(["content": [["type": "text", "text": "Ring Status is no longer connected to this app. The user can connect it again in Ring Status, under Connect to AI."]], "isError": true])
            }
            let (text, isError) = call(tool, params["arguments"] as? [String: Any] ?? [:], now: now, history: history)
            return result(["content": [["type": "text", "text": text]], "isError": isError])
        default:
            return ["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": "Method not found"]]
        }
    }

    private static func call(_ tool: Tool, _ arguments: [String: Any], now: Date, history: () -> RingHistory.Saved?) -> (text: String, isError: Bool) {
        var days: [String: String] = [:]
        for (name, value) in arguments {
            guard tool.arguments[name] != nil else {
                let accepted = tool.arguments.isEmpty ? "takes no arguments" : "takes only \(tool.arguments.keys.sorted().joined(separator: ", "))"
                return ("\(tool.name) \(accepted).", true)
            }
            guard let day = value as? String, RingHistory.date(day) != nil else {
                return ("\(name) must be a real date as YYYY-MM-DD, for example \(RingHistory.day(now)).", true)
            }
            days[name] = day
        }
        if let missing = tool.required.first(where: { days[$0] == nil }) {
            return ("\(tool.name) needs \(missing) as YYYY-MM-DD.", true)
        }
        if tool.name == "get_ring_status" { return ringStatus(now: now, history: history) }
        let saved = history()
        // The file can be older than the app promises when Ring Status hasn't run for days.
        let oldest = RingHistory.day(now, adding: 1 - RingHistory.length)
        let history = saved.map { RingHistory.Saved(updatedAt: $0.updatedAt, days: $0.days.filter { $0.key >= oldest }) }
        guard let history, let first = history.days.keys.min(), let last = history.days.keys.max() else {
            return ("No history yet. Open Ring Status on this Mac, sign in with Oura and try again in a minute.", true)
        }
        let coverage = "Today is \(RingHistory.day(now)). Saved days: \(first) to \(last). \(age(history.updatedAt, now: now))\n"
        if let day = days["day"] {
            guard let saved = history.days[day] else { return (coverage + "Nothing saved for \(day).", true) }
            let note = day == RingHistory.day(now) ? missingSleep(saved) : ""
            return (coverage + note + json(saved.merging(["day": day]) { $1 }), false)
        }
        let end = days["end_date"] ?? RingHistory.day(now)
        let start = days["start_date"] ?? RingHistory.day(RingHistory.date(end)!, adding: -13)
        guard start <= end else { return ("start_date must not be after end_date.", true) }
        let rows = history.days.filter { $0.key >= start && $0.key <= end }.sorted { $0.key < $1.key }
        guard !rows.isEmpty else { return (coverage + "Nothing saved from \(start) to \(end).", true) }
        let note = rows.last.map { $0.key == RingHistory.day(now) ? missingSleep($0.value) : "" } ?? ""
        return (coverage + note + rows.map { json(RingHistory.row($0.key, $0.value)) }.joined(separator: "\n"), false)
    }

    /// Says why today's sleep and readiness are absent, so the assistant doesn't guess. Empty when today has its sleep.
    private static func missingSleep(_ today: RingHistory.Document?) -> String {
        guard today?["sleep"] == nil, today?["readiness"] == nil, today?["sleep_periods"] == nil else { return "" }
        let slots = (today?["heart_rate"] as? RingHistory.Document)?["average_bpm_15_min"] as? [Any] ?? []
        let measured = slots.lastIndex { !($0 is NSNull) }.map { slot in
            String(format: " Heart rate today was last measured around %02d:%02d.", slot / 4, slot % 4 * 15)
        } ?? ""
        return "Oura has no sleep or readiness for today.\(measured) The night may not have synced yet, or the ring didn't measure it, for example because its battery was empty.\n"
    }

    /// Two decimals; JSONSerialization would write 0.06 as 0.059999999999999998.
    static func rounded(_ value: Any) -> Any {
        if let value = value as? [String: Any] { return value.mapValues(rounded) }
        if let value = value as? [Any] { return value.map(rounded) }
        guard let number = value as? NSNumber, CFGetTypeID(number) == CFNumberGetTypeID(), CFNumberIsFloatType(number) else { return value }
        return NSDecimalNumber(string: String(format: "%.2f", number.doubleValue))
    }

    private static func json(_ value: [String: Any]) -> String {
        let data = try? JSONSerialization.data(withJSONObject: rounded(value), options: [.sortedKeys, .withoutEscapingSlashes])
        return data.map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }

    private static func age(_ updatedAt: Date, now: Date) -> String {
        let elapsed = max(0, now.timeIntervalSince(updatedAt))
        return "Last updated \(Int(elapsed / 60)) minutes ago\(elapsed > staleAfter ? "; Ring Status may not be running" : "")."
    }

    private static func ringStatus(now: Date, history: () -> RingHistory.Saved?) -> (text: String, isError: Bool) {
        guard let data = try? Data(contentsOf: AIConnect.dataFile),
              let ring = try? RingData.decoder.decode(RingData.self, from: data),
              let json = String(data: data, encoding: .utf8)
        else {
            return ("No ring data yet. Open Ring Status on this Mac and sign in with Oura.", true)
        }
        if !Calendar.current.isDate(ring.updatedAt, inSameDayAs: now) {
            return ("Ring Status has no data for today yet (last update \(ring.updatedAt.formatted())). Open Ring Status on this Mac to refresh it.", true)
        }
        let hasNight = ring.lastNightSleepMinutes != nil || ring.last7Days.last?.sleep != nil || ring.last7Days.last?.readiness != nil
        let note = !hasNight ? missingSleep(history()?.days[RingHistory.day(now)]) : ""
        return (age(ring.updatedAt, now: now) + "\n" + note + json, false)
    }

    static var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"
    }

    private static func send(_ message: [String: Any]) {
        guard var data = try? JSONSerialization.data(withJSONObject: message, options: [.withoutEscapingSlashes]) else { return }
        data.append(0x0A)
        FileHandle.standardOutput.write(data)
    }
}

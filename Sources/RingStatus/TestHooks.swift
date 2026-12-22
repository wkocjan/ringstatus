import Foundation

/// Every RINGSTATUS_* environment variable, for screenshots and manual testing. None is set in normal use.
enum TestHooks {
    private static let environment = ProcessInfo.processInfo.environment

    /// loaded | nudges | resting | synced-pending | loading | failed | signed-out | missing-client: a state without the network.
    static let fixture = environment["RINGSTATUS_FIXTURE"]
    /// A path: writes the open panel to it as PNG, and the menu bar icon next to it as `-menubar.png`.
    static let snapshotPath = environment["RINGSTATUS_SNAPSHOT"]
    /// 1: opens the panel after launch.
    static let opensPanel = environment["RINGSTATUS_OPEN_PANEL"] == "1" || snapshotPath != nil
    /// dark | light
    static let appearance = environment["RINGSTATUS_APPEARANCE"]
    /// A row's title, e.g. Temperature: shows its chart as if clicked.
    static let chart = environment["RINGSTATUS_CHART"].flatMap(PanelRow.init(rawValue:))
    /// 1: starts Oura sign-in after launch.
    static let signsIn = environment["RINGSTATUS_SIGN_IN"] == "1"
    /// move | breathe | charge: posts a sample of that notification after launch.
    static let notification = environment["RINGSTATUS_TEST_NOTIFICATION"].flatMap(Nudge.Kind.init(rawValue:))
    /// A path for the ring data the MCP server reads, instead of Application Support. Fixtures never touch the real one.
    static let dataFile = environment["RINGSTATUS_DATA_FILE"] ?? (fixture == nil ? nil : NSTemporaryDirectory() + "RingStatus-fixture/ring-data.json")
    /// A path to use instead of ~/.codex/config.toml when connecting ChatGPT.
    static let codexConfig = environment["RINGSTATUS_CODEX_CONFIG"]
    /// Seconds for every breathing break instead of 60.
    static let breathLength = environment["RINGSTATUS_BREATH_LENGTH"].flatMap(Int.init)

    /// RINGSTATUS_BREATHE=<seconds> starts a breathing break at launch (0 shows its finish screen);
    /// RINGSTATUS_EXERCISE=squats|pushUps|plank starts an exercise.
    /// RINGSTATUS_EXERCISE_DONE=1 opens that exercise on its finish screen.
    static var initialBreak: Break? {
        if let seconds = environment["RINGSTATUS_BREATHE"].flatMap(Int.init) { return Break(activity: .breathing(seconds: seconds)) }
        guard let exercise = environment["RINGSTATUS_EXERCISE"].flatMap(Exercise.init(rawValue:)) else { return nil }
        var exerciseBreak = Break(activity: .exercise(exercise))
        exerciseBreak.isFinishedEarly = environment["RINGSTATUS_EXERCISE_DONE"] == "1"
        return exerciseBreak
    }
}

import Foundation

/// Every RINGSTATUS_* environment variable, for screenshots and manual testing. None is set in normal use.
enum TestHooks {
    private static let environment = ProcessInfo.processInfo.environment

    /// loaded | nudges | synced-pending | loading | failed | signed-out | missing-client: a state without the network.
    static let fixture = environment["RINGSTATUS_FIXTURE"]
    /// A path: writes the open panel to it as PNG, and the menu bar icon next to it as `-menubar.png`.
    static let snapshotPath = environment["RINGSTATUS_SNAPSHOT"]
    /// 1: opens the panel after launch.
    static let opensPanel = environment["RINGSTATUS_OPEN_PANEL"] == "1" || snapshotPath != nil
    /// dark | light
    static let appearance = environment["RINGSTATUS_APPEARANCE"]
    /// 1: starts Oura sign-in after launch.
    static let signsIn = environment["RINGSTATUS_SIGN_IN"] == "1"
    /// 1: posts a sample nudge notification after launch.
    static let postsNotification = environment["RINGSTATUS_TEST_NOTIFICATION"] == "1"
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

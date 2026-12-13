import AppKit
import Foundation
import Observation

/// A breathing break or an exercise in progress.
struct Break: Equatable {
    enum Activity: Equatable {
        case breathing(seconds: Int)
        case exercise(Exercise)
    }

    let activity: Activity
    let startedAt = Date()
    /// Set when the user taps Done before a timed exercise runs out.
    var isFinishedEarly = false

    /// The nudge this break answers; starting the break snoozes it.
    var answers: Nudge.Kind {
        switch activity {
        case .breathing: .breathe
        case .exercise: .move
        }
    }

    /// Rep exercises have no fixed length.
    var seconds: Int? {
        switch activity {
        case .breathing(let seconds): seconds
        case .exercise(let exercise): exercise.seconds
        }
    }

    /// While a timed break runs; nil once it's finished early or has no fixed length.
    var interval: DateInterval? {
        guard !isFinishedEarly, let seconds else { return nil }
        return DateInterval(start: startedAt, duration: Double(seconds))
    }
}

@MainActor
@Observable
final class OuraStore {
    static let shared = OuraStore()

    enum Phase: Equatable {
        case missingClient
        case signedOut
        case loading
        case loaded
        case failed(String)
    }

    private(set) var phase: Phase = .loading
    private(set) var snapshot: Snapshot?
    private(set) var activeBreak: Break? = TestHooks.initialBreak
    private(set) var updatedAt: Date?
    private(set) var isSigningIn = false
    private(set) var signInError: String?
    /// The sign-in session a refresh is running for; a new account doesn't wait for the old one's.
    private var refreshingSession: Int?

    private let auth = OuraAuth()
    private var timer: Timer?
    private var observesWake = false
    nonisolated private static let maxAge: TimeInterval = 5 * 60
    private static let breathSeconds = TestHooks.breathLength ?? 60

    func start() {
        if let fixture = TestHooks.fixture { return applyFixture(fixture) }
        guard auth.hasClient else { phase = .missingClient; return }
        guard auth.hasTokens else { phase = .signedOut; return }
        Task { await refresh(force: true) }
        // Nudges and the menu bar stay current with the panel closed; activity syncs about every 5 minutes.
        if timer == nil {
            timer = Timer.scheduledTimer(withTimeInterval: 10 * 60, repeats: true) { [weak self] _ in
                Task { @MainActor [weak self] in await self?.refresh(force: true) }
            }
        }
        if !observesWake {
            observesWake = true
            NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                // The network isn't up yet right after wake.
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(5))
                    await self?.refresh(force: true)
                }
            }
        }
    }

    func refresh(force: Bool = false) async {
        let session = auth.session
        guard TestHooks.fixture == nil, auth.hasTokens, refreshingSession != session else { return }
        if !force, let updatedAt, Self.isCurrent(updatedAt) { return }
        refreshingSession = session
        defer { if refreshingSession == session { refreshingSession = nil } }
        dropIfFromAnotherDay()
        if snapshot == nil { phase = .loading }
        let day = Calendar.current.startOfDay(for: .now)
        do {
            var fresh = try await OuraAPI(auth: auth).snapshot()
            // Results for an account that has since signed out are dropped.
            guard auth.session == session, auth.hasTokens else { return }
            guard Calendar.current.startOfDay(for: .now) == day else {
                // Midnight passed while loading: these are yesterday's numbers.
                Task { await refresh(force: true) }
                return
            }
            fresh.nudges = Nudge.current(for: fresh)
            snapshot = fresh
            updatedAt = Date()
            NudgeNotifier.update(fresh.nudges)
            phase = .loaded
            InstallPing.sendIfDue()
        } catch OuraError.signedOut {
            if auth.session == session { signOut() }
        } catch {
            guard auth.session == session, auth.hasTokens else { return }
            dropIfFromAnotherDay()
            // Scores already on screen stay more useful than an error.
            if snapshot != nil { return }
            phase = .failed(Self.describe(error))
        }
    }

    /// Yesterday's steps and nudges would read as today's.
    private func dropIfFromAnotherDay() {
        guard let updatedAt, !Calendar.current.isDateInToday(updatedAt) else { return }
        snapshot = nil
        self.updatedAt = nil
        NudgeNotifier.update([])
    }

    /// Loaded today, within `maxAge`, and not in the future after a clock change.
    nonisolated static func isCurrent(_ updatedAt: Date, now: Date = .now) -> Bool {
        let age = now.timeIntervalSince(updatedAt)
        return age >= 0 && age < maxAge && Calendar.current.isDate(updatedAt, inSameDayAs: now)
    }

    func signIn() {
        guard !isSigningIn else { return }
        isSigningIn = true
        signInError = nil
        Task {
            defer { isSigningIn = false }
            do {
                try await auth.signIn()
                if !UserDefaults.standard.bool(forKey: "loginItemOffered") {
                    UserDefaults.standard.set(true, forKey: "loginItemOffered")
                    LoginItem.shared.set(true)
                }
                start()
            } catch is CancellationError {
            } catch OuraError.message(let text) {
                signInError = text
            } catch {
                NSLog("RingStatus sign-in failed: %@", String(describing: error))
                signInError = "Couldn’t sign in. Try again."
            }
        }
    }

    func snooze(_ kind: Nudge.Kind) {
        NudgeSnooze.snooze(kind)
        snapshot?.nudges.removeAll { $0.kind == kind }
    }

    func startBreathing() { begin(Break(activity: .breathing(seconds: Self.breathSeconds))) }
    func startExercise(_ exercise: Exercise) { begin(Break(activity: .exercise(exercise))) }
    func finishBreakEarly() { activeBreak?.isFinishedEarly = true }
    func endBreak() { activeBreak = nil }

    private func begin(_ newBreak: Break) {
        snooze(newBreak.answers)
        activeBreak = newBreak
    }

    func signOut() {
        signInError = nil
        auth.signOut { [weak self] in
            // Shown only while still signed out; a later sign-in has replaced the tokens anyway.
            guard let self, !self.auth.hasTokens else { return }
            self.signInError = "Couldn’t remove your Oura sign-in from the keychain. Delete “app.ringstatus.oauth” in Keychain Access."
        }
        StressHistory.clear()
        NudgeSnooze.clear()
        NudgeNotifier.reset()
        timer?.invalidate()
        timer = nil
        snapshot = nil
        updatedAt = nil
        phase = .signedOut
    }

    private static func describe(_ error: Error) -> String {
        switch error {
        case OuraError.http(403): "Oura refused access. Sign out and in again to grant the Daily scope."
        case OuraError.http(429): "Oura is rate limiting requests. It will retry shortly."
        case OuraError.http(let status) where status >= 500: "Oura’s servers aren’t responding."
        case let error as URLError where error.code == .notConnectedToInternet: "You’re offline."
        default: "Couldn’t load your scores."
        }
    }

    // MARK: Fixtures

    private func applyFixture(_ name: String) {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: .now)
        let sample: [(Int?, Int?, Int?)] = [(78, 81, 74), (84, 88, 69), (71, 66, 82), (80, 79, 90), (86, 85, 77), (75, 72, 68), (82, 84, 71)]
        var days = sample.enumerated().map { index, s in
            DayScores(day: calendar.date(byAdding: .day, value: index - 6, to: today)!, readiness: s.0, sleep: s.1, activity: s.2)
        }
        switch name {
        case "loaded":
            snapshot = Snapshot(days: days, sleepDuration: 7 * 3600 + 42 * 60, restingHeartRate: 52,
                                stress: Stress(highSeconds: 75 * 60, summary: nil),
                                battery: Battery(level: 82, isCharging: false), steps: 6_412, moveGoal: 0.64)
            updatedAt = Date().addingTimeInterval(-4 * 60)
            phase = .loaded
        case "nudges":
            snapshot = Snapshot(days: days, sleepDuration: 7 * 3600 + 42 * 60, restingHeartRate: 52,
                                stress: Stress(highSeconds: 95 * 60, summary: "stressful"),
                                battery: Battery(level: 14, isCharging: false), steps: 1_266, moveGoal: 0.18,
                                nudges: [.move(minutes: 65)])
            updatedAt = Date()
            phase = .loaded
        case "synced-pending":
            days[6] = DayScores(day: today)
            snapshot = Snapshot(days: days, sleepDuration: nil, restingHeartRate: nil)
            updatedAt = Date()
            phase = .loaded
        case "loading": phase = .loading
        case "failed": phase = .failed("Oura’s servers aren’t responding.")
        case "missing-client": phase = .missingClient
        default: phase = .signedOut
        }
    }
}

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

    private var historyLoad: Task<Void, Never>?

    private let auth = OuraAuth()
    private var timer: Timer?
    private var observesWake = false
    nonisolated private static let maxAge: TimeInterval = 5 * 60
    private static let breathSeconds = TestHooks.breathLength ?? 60

    func start() {
        if let fixture = TestHooks.fixture { return applyFixture(fixture) }
        guard auth.hasClient else { phase = .missingClient; return }
        guard auth.hasTokens else {
            // The keychain item can disappear without a sign-out.
            AIConnect.deleteData()
            phase = .signedOut
            return
        }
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
        // Before the network, so files are cleaned up even while Oura can't be reached.
        AIConnect.shared.reload()
        AIConnect.deleteDataFromAnotherDay()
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
            NudgeNotifier.update(fresh.nudges + [Nudge.lowBattery(fresh.battery)].compactMap { $0 })
            AIConnect.shared.save(fresh, updatedAt: updatedAt)
            phase = .loaded
            InstallPing.sendIfDue()
            saveHistory()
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

    /// Keeps the MCP server's history current while Claude or ChatGPT is connected; the panel never waits for it.
    func saveHistory() {
        guard TestHooks.fixture == nil, auth.hasTokens, AIConnect.shared.isEnabled, historyLoad == nil else { return }
        historyLoad = Task {
            await loadHistory()
            if !Task.isCancelled { historyLoad = nil }
        }
    }

    /// Stops asking Oura as soon as no assistant is connected or the account is gone.
    func cancelHistory() {
        historyLoad?.cancel()
        historyLoad = nil
    }

    private func loadHistory() async {
        let now = Date()
        let oldest = RingHistory.day(now, adding: 1 - RingHistory.length)
        // The first load of a day reads everything; later ones only the days that can still change.
        let saved = RingHistory.load().flatMap { Calendar.current.isDate($0.updatedAt, inSameDayAs: now) ? $0 : nil }
        let start = saved == nil ? oldest : RingHistory.day(now, adding: -6)
        do {
            let api = OuraAPI(auth: auth), end = RingHistory.day(now, adding: 1)
            let fetched = try await api.history(from: start, to: end)
            var days = RingHistory.merge(fetched.documents, into: saved?.days ?? [:], from: start, oldest: oldest)
            var incomplete = saved == nil ? fetched.failed : []
            if let missing = saved?.incomplete, !missing.isEmpty {
                let retried = try await api.history(from: oldest, to: end, only: missing)
                days = RingHistory.merge(retried.documents, into: days, from: oldest, oldest: oldest)
                incomplete = retried.failed
            }
            // Signed out or disconnected while loading: the files are gone and must stay gone.
            guard !Task.isCancelled else { return }
            // Midnight passed while loading: yesterday's files are already deleted, so start over.
            guard Calendar.current.isDate(now, inSameDayAs: .now) else { return await loadHistory() }
            try RingHistory.save(.init(updatedAt: now, days: days, incomplete: incomplete))
        } catch {
            if !Task.isCancelled { NSLog("RingStatus history failed: %@", String(describing: error)) }
        }
    }

    /// Yesterday's steps and nudges would read as today's.
    private func dropIfFromAnotherDay() {
        guard let updatedAt, !Calendar.current.isDateInToday(updatedAt) else { return }
        snapshot = nil
        self.updatedAt = nil
        NudgeNotifier.update([])
        AIConnect.deleteData()
    }

    /// Loaded today, within `maxAge`, and not in the future after a clock change.
    nonisolated static func isCurrent(_ updatedAt: Date, now: Date = .now) -> Bool {
        let age = now.timeIntervalSince(updatedAt)
        return age >= 0 && age < maxAge && Calendar.current.isDate(updatedAt, inSameDayAs: now)
    }

    func signIn() { Task { await signInAndLoad() } }

    var needsNewConsent: Bool { auth.needsNewConsent }

    /// Older sign-ins lack workouts, tags and heart rate, which only the AI tools use, so Oura asks when one is connected.
    /// Canceling keeps the current sign-in and returns false, so nothing gets connected.
    func renewConsentIfNeeded() async -> Bool {
        auth.needsNewConsent ? await signInAndLoad() : true
    }

    /// Whether the sign-in succeeded.
    @discardableResult
    private func signInAndLoad() async -> Bool {
        guard !isSigningIn else { return false }
        isSigningIn = true
        signInError = nil
        defer { isSigningIn = false }
        do {
            try await auth.signIn()
            // Signing in again can switch accounts, so nothing loaded before may stay.
            forgetAccountData()
            if !UserDefaults.standard.bool(forKey: "loginItemOffered") {
                UserDefaults.standard.set(true, forKey: "loginItemOffered")
                LoginItem.shared.set(true)
            }
            start()
            return true
        } catch is CancellationError {
        } catch OuraError.message(let text) {
            showSignInError(text)
        } catch {
            NSLog("RingStatus sign-in failed: %@", String(describing: error))
            showSignInError("Couldn’t sign in. Try again.")
        }
        return false
    }

    private func forgetAccountData() {
        StressHistory.clear()
        NudgeSnooze.clear()
        NudgeNotifier.reset()
        cancelHistory()
        AIConnect.deleteData()
        OuraAPI.forgetRefusals()
        snapshot = nil
        updatedAt = nil
    }

    /// The panel shows sign-in errors only while signed out.
    private func showSignInError(_ text: String) {
        if auth.hasTokens { AIConnect.alert(text) } else { signInError = text }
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
        forgetAccountData()
        timer?.invalidate()
        timer = nil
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
        let sample: [(Int?, Int?, Int?)] = [(76, 74, 80), (81, 83, 66), (69, 71, 75), (77, 80, 83), (80, 77, 72), (73, 70, 85), (82, 86, 79), (78, 81, 74), (84, 88, 69), (71, 66, 82), (80, 79, 90), (86, 85, 77), (75, 72, 68), (82, 84, 71)]
        var days = sample.enumerated().map { index, s in
            DayScores(day: calendar.date(byAdding: .day, value: index - 13, to: today)!, readiness: s.0, sleep: s.1, activity: s.2)
        }
        let sleepMinutes = [419, 457, 398, 436, 448, 405, 476, 431, 468, 389, 442, 495, 402, 462], heartRates = [55, 54, 56, 54, 53, 56, 52, 54, 52, 57, 53, 51, 55, 52]
        let temperatures = [-0.2, 0.1, 0.3, 0.2, 0.1, 0.2, 0.0, -0.1, 0.0, 0.4, nil, -0.2, 0.1, 0.3], steps = [9_120, 5_480, 8_870, 11_240, 6_980, 9_310, 7_655, 8_214, 5_930, 10_482, 12_051, 7_344, 4_876, 6_412]
        let stress: [(Int, String?)] = [(45, "normal"), (0, "restored"), (120, "stressful"), (30, "normal"), (60, "normal"), (15, "restored"), (90, "normal"),
                                        (165, "stressful"), (45, "normal"), (30, "restored"), (75, "normal"), (0, "restored"), (105, "stressful"), (75, nil)]
        for index in days.indices {
            days[index].stress = Stress(highSeconds: stress[index].0 * 60, summary: stress[index].1)
            days[index].sleepDuration = TimeInterval(sleepMinutes[index] * 60)
            days[index].restingHeartRate = heartRates[index]
            days[index].temperatureDeviation = temperatures[index]
            days[index].steps = steps[index]
            days[index].moveGoal = Double(steps[index]) / 10_000
        }
        switch name {
        case "loaded":
            snapshot = Snapshot(days: days,
                                battery: Battery(level: 82, isCharging: false))
            updatedAt = Date().addingTimeInterval(-4 * 60)
            AIConnect.shared.save(snapshot, updatedAt: updatedAt)
            phase = .loaded
        case "nudges":
            days[13].steps = 1_266
            days[13].moveGoal = 0.18
            days[13].stress = Stress(highSeconds: 95 * 60, summary: "stressful")
            snapshot = Snapshot(days: days,
                                battery: Battery(level: 14, isCharging: false),
                                nudges: [.move(minutes: 65)])
            updatedAt = Date()
            phase = .loaded
        case "resting":
            days[13].activity = nil
            snapshot = Snapshot(days: days, battery: Battery(level: 82, isCharging: false), isResting: true)
            updatedAt = Date()
            phase = .loaded
        case "synced-pending":
            days[13] = DayScores(day: today)
            snapshot = Snapshot(days: days)
            updatedAt = Date()
            phase = .loaded
        case "loading": phase = .loading
        case "failed": phase = .failed("Oura’s servers aren’t responding.")
        case "missing-client": phase = .missingClient
        default: phase = .signedOut
        }
    }
}

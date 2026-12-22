import AppKit
import Foundation
import UserNotifications

/// Something worth doing right now, worked out from the ring's latest data.
enum Nudge: Equatable {
    enum Kind: String, CaseIterable { case move, breathe, charge }

    /// Still for this many minutes in a row.
    case move(minutes: Int)
    /// High stress rose by this many minutes within the last hour.
    case breathe(minutes: Int)
    /// The ring's battery is low. Only a notification: the panel and the menu bar icon already show it.
    case charge(level: Int)

    var kind: Kind {
        switch self {
        case .move: .move
        case .breathe: .breathe
        case .charge: .charge
        }
    }

    var symbol: String {
        switch self {
        case .move: "figure.walk"
        case .breathe: "wind"
        case .charge: "battery.25percent"
        }
    }

    var title: String {
        switch self {
        case .move: "Time to move"
        case .breathe: "Time to breathe"
        case .charge: "Charge your ring"
        }
    }

    var detail: String {
        switch self {
        case .move(let minutes): "Still for \(Format.duration(minutes: minutes))."
        case .breathe(let minutes): "Stress up \(Format.duration(minutes: minutes)) this hour."
        case .charge(let level): "Battery at \(level)%."
        }
    }

    /// The nudges that apply now, most pressing first, without the ones the user snoozed.
    /// Records today's stress total, so call it once per fresh snapshot.
    static func current(for snapshot: Snapshot) -> [Nudge] {
        [
            snapshot.stress.flatMap { StressHistory.record(highSeconds: $0.highSeconds) },
            snapshot.battery?.isCharging == true || snapshot.isResting ? nil : stillness(classes: snapshot.activityClasses, start: snapshot.activityStart),
        ]
        .compactMap { $0 }
        .filter { !NudgeSnooze.isSnoozed($0.kind) }
    }

    /// Oura has the battery level from the last sync with the phone, so an old reading may be from before a charge.
    static func lowBattery(_ battery: Battery?, now: Date = .now) -> Nudge? {
        guard let battery, battery.isLow, let readAt = battery.readAt, now.timeIntervalSince(readAt) < 6 * 3600 else { return nil }
        return .charge(level: battery.level)
    }

    /// Minutes since the last real break at the end of today's 5-minute activity classes,
    /// when they reach up to the last 20 minutes and the ring was worn.
    static func stillness(classes: String?, start: Date?, now: Date = .now) -> Nudge? {
        guard let classes, let start, !classes.isEmpty else { return nil }
        let dataEnd = start.addingTimeInterval(Double(classes.count) * 300)
        // The block in progress can end a few minutes ahead; anything further means the clock is off.
        let age = now.timeIntervalSince(dataEnd)
        guard age > -10 * 60, age < 20 * 60 else { return nil }
        let minutes = stillBlocks(in: classes) * 5
        return minutes >= 50 ? .move(minutes: minutes) : nil
    }

    /// Oura's codes: '0' ring off, '1' rest, '2' inactive, '3' low, '4'+ medium and high activity.
    /// Sitting at a desk shows up as 2s with stray 1s and single 3s (reaching, fidgeting), so a break
    /// is the ring coming off, medium activity, or at least 10 minutes of low activity.
    static func stillBlocks(in classes: String) -> Int {
        var still = 0
        var lowRun = 0
        for code in classes.reversed() {
            switch code {
            case "1", "2":
                still += lowRun + 1
                lowRun = 0
            case "3":
                lowRun += 1
                if lowRun == 2 { return still }
            default:
                return still
            }
        }
        return still + lowRun
    }
}

/// Today's high-stress totals over time, so a rise in the last hour can be told from a stressful morning.
enum StressHistory {
    private static let key = "stressSamples"
    private static let window: TimeInterval = 3600
    /// Oura counts stress in 15-minute blocks; two in an hour is a real rise, one is noise.
    private static let threshold = 30 * 60

    /// Records today's high-stress total; returns a breathe nudge for a rise within the last hour.
    static func record(highSeconds: Int) -> Nudge? {
        let now = Date().timeIntervalSince1970
        let today = Calendar.current.startOfDay(for: .now).timeIntervalSince1970
        var samples = (UserDefaults.standard.array(forKey: key) as? [[Double]] ?? [])
            .filter { $0.count == 2 && $0[0] >= today && $0[0] <= now && now - $0[0] < 3 * 3600 }
        let nudge = nudge(highSeconds: highSeconds, samples: samples, now: now)
        samples.append([now, Double(highSeconds)])
        UserDefaults.standard.set(samples, forKey: key)
        return nudge
    }

    static func clear() {
        UserDefaults.standard.removeObject(forKey: key)
    }

    /// Compares today's total with the oldest sample from the last hour, so a gap in readings
    /// never counts older stress as this hour's. Samples are [time, high-stress seconds] pairs.
    static func nudge(highSeconds: Int, samples: [[Double]], now: TimeInterval) -> Nudge? {
        let baseline = samples.first { $0[0] >= now - window }
        let rise = baseline.map { highSeconds - Int($0[1]) } ?? 0
        return rise >= threshold ? .breathe(minutes: rise / 60) : nil
    }
}

/// A nudge the user acted on or dismissed stays hidden for an hour.
enum NudgeSnooze {
    private static let duration: TimeInterval = 60 * 60

    static func snooze(_ kind: Nudge.Kind) {
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: "snoozed.\(kind.rawValue)")
    }

    static func isSnoozed(_ kind: Nudge.Kind) -> Bool {
        let key = "snoozed.\(kind.rawValue)"
        let elapsed = Date().timeIntervalSince1970 - UserDefaults.standard.double(forKey: key)
        // A snooze from the future (clock set back) is dropped, so it can't come back later.
        if elapsed < 0 { UserDefaults.standard.removeObject(forKey: key) }
        return elapsed >= 0 && elapsed < duration
    }

    static func clear() {
        for kind in Nudge.Kind.allCases { UserDefaults.standard.removeObject(forKey: "snoozed.\(kind.rawValue)") }
    }
}

/// Posts a notification once per nudge, while the user is at the Mac.
@MainActor
enum NudgeNotifier {
    static let enabledKey = "nudgeNotifications"

    /// Notifications are on until the user turns them off.
    static func registerDefaults() {
        UserDefaults.standard.register(defaults: [enabledKey: true])
    }

    /// A low battery lasts for hours, so it is worth one reminder a day.
    nonisolated static func quietPeriod(_ kind: Nudge.Kind) -> TimeInterval { kind == .charge ? 24 * 3600 : 3600 }
    /// Nudges in the latest snapshot.
    private static var current: Set<Nudge.Kind> = []
    /// Nudges already notified (or skipped for the quiet period) since they appeared.
    private static var handled: Set<Nudge.Kind> = []
    private static var deliveries: [Nudge.Kind: Task<Void, Never>] = [:]

    private static var isEnabled: Bool { UserDefaults.standard.bool(forKey: enabledKey) }

    /// A nudge that appears while the user is away or notifications are off is notified once they're back.
    static func update(_ nudges: [Nudge]) {
        current = Set(nudges.map(\.kind))
        handled.formIntersection(current)
        // A battery that stays low is worth another reminder once its quiet period ends.
        handled.remove(.charge)
        for kind in deliveries.keys where !current.contains(kind) { deliveries.removeValue(forKey: kind)?.cancel() }
        guard isEnabled, isUserAtMac else { return }
        for nudge in nudges where !handled.contains(nudge.kind) && deliveries[nudge.kind] == nil {
            let elapsed = Date().timeIntervalSince1970 - UserDefaults.standard.double(forKey: lastKey(nudge.kind))
            if elapsed < 0 { UserDefaults.standard.removeObject(forKey: lastKey(nudge.kind)) }
            if elapsed >= 0, elapsed <= quietPeriod(nudge.kind) {
                handled.insert(nudge.kind)
                continue
            }
            deliveries[nudge.kind] = Task { await deliver(nudge) }
        }
    }

    /// Forgets the signed-out account's nudges and takes its notifications off screen.
    static func reset() {
        deliveries.values.forEach { $0.cancel() }
        deliveries = [:]
        current = []
        handled = []
        Nudge.Kind.allCases.forEach { UserDefaults.standard.removeObject(forKey: lastKey($0)) }
        let center = UNUserNotificationCenter.current()
        center.removeAllPendingNotificationRequests()
        center.removeAllDeliveredNotifications()
    }

    private static func deliver(_ nudge: Nudge) async {
        defer { if !Task.isCancelled { deliveries[nudge.kind] = nil } }
        let center = UNUserNotificationCenter.current()
        guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return }
        // The permission prompt can stay up a while; the nudge may be gone, snoozed or switched off by then.
        guard !Task.isCancelled, isEnabled, current.contains(nudge.kind), !NudgeSnooze.isSnoozed(nudge.kind) else { return }
        let request = request(for: nudge)
        guard (try? await center.add(request)) != nil else { return }
        // Signed out or the nudge ended while it was being added: take it back and record nothing.
        guard !Task.isCancelled else {
            center.removeDeliveredNotifications(withIdentifiers: [request.identifier])
            return
        }
        handled.insert(nudge.kind)
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: lastKey(nudge.kind))
    }

    /// Turned off for Ring Status in System Settings; only the user can turn them back on, there.
    static func isDenied() async -> Bool {
        await UNUserNotificationCenter.current().notificationSettings().authorizationStatus == .denied
    }

    /// Asks for permission at once, instead of with the first nudge, or opens System Settings if it was refused before.
    static func enable() async {
        if await isDenied() {
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=app.ringstatus")!)
        } else {
            _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
        }
    }

    /// Shows a nudge right away, for the RINGSTATUS_TEST_NOTIFICATION hook.
    static func post(_ nudge: Nudge) {
        Task {
            let center = UNUserNotificationCenter.current()
            guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return }
            try? await center.add(request(for: nudge))
        }
    }

    /// Unique per delivery, so taking back a cancelled one never removes a newer one.
    private static func request(for nudge: Nudge) -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.title = nudge.title
        content.body = nudge.detail
        return UNNotificationRequest(identifier: "\(nudge.kind.rawValue).\(UUID().uuidString)", content: content, trigger: nil)
    }

    private static func lastKey(_ kind: Nudge.Kind) -> String { "lastNudge.\(kind.rawValue)" }

    /// Any keyboard or pointer input in the last two minutes.
    private static var isUserAtMac: Bool {
        let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
        return idle < 120
    }
}

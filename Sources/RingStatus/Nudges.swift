import AppKit
import Foundation
import UserNotifications

/// Something worth doing right now, worked out from the ring's latest data.
enum Nudge: Equatable {
    enum Kind: String { case move, breathe }

    /// Still for this many minutes in a row.
    case move(minutes: Int)
    /// High stress rose by this many minutes within the last hour.
    case breathe(minutes: Int)

    var kind: Kind {
        switch self {
        case .move: .move
        case .breathe: .breathe
        }
    }

    var symbol: String {
        switch self {
        case .move: "figure.walk"
        case .breathe: "wind"
        }
    }

    var title: String {
        switch self {
        case .move: "Time to move"
        case .breathe: "Time to breathe"
        }
    }

    var detail: String {
        switch self {
        case .move(let minutes): "Still for \(Format.duration(minutes: minutes))."
        case .breathe(let minutes): "Stress up \(Format.duration(minutes: minutes)) this hour."
        }
    }

    /// The nudges that apply now, most pressing first, without the ones the user snoozed.
    /// Records today's stress total, so call it once per fresh snapshot.
    static func current(for snapshot: Snapshot) -> [Nudge] {
        [
            snapshot.stress.flatMap { StressHistory.record(highSeconds: $0.highSeconds) },
            snapshot.battery?.isCharging == true ? nil : stillness(classes: snapshot.activityClasses, start: snapshot.activityStart),
        ]
        .compactMap { $0 }
        .filter { !NudgeSnooze.isSnoozed($0.kind) }
    }

    /// Minutes since the last real break at the end of today's 5-minute activity classes,
    /// when they reach up to the last 20 minutes and the ring was worn.
    private static func stillness(classes: String?, start: Date?, now: Date = .now) -> Nudge? {
        guard let classes, let start, !classes.isEmpty else { return nil }
        let dataEnd = start.addingTimeInterval(Double(classes.count) * 300)
        guard now.timeIntervalSince(dataEnd) < 20 * 60 else { return nil }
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
            .filter { $0.count == 2 && $0[0] >= today && now - $0[0] < 3 * 3600 }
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
        Date().timeIntervalSince1970 - UserDefaults.standard.double(forKey: "snoozed.\(kind.rawValue)") < duration
    }
}

/// Posts a notification when a nudge first appears, only while the user is at the Mac.
@MainActor
enum NudgeNotifier {
    static let enabledKey = "nudgeNotifications"

    /// Notifications are on until the user turns them off.
    static func registerDefaults() {
        UserDefaults.standard.register(defaults: [enabledKey: true])
    }
    private static let quietPeriod: TimeInterval = 60 * 60
    private static var active: Set<Nudge.Kind> = []

    static func update(_ nudges: [Nudge]) {
        let kinds = Set(nudges.map(\.kind))
        defer { active = kinds }
        guard UserDefaults.standard.bool(forKey: enabledKey), isUserAtMac else { return }
        for nudge in nudges where !active.contains(nudge.kind) {
            let key = "lastNudge.\(nudge.kind.rawValue)"
            guard Date().timeIntervalSince1970 - UserDefaults.standard.double(forKey: key) > quietPeriod else { continue }
            UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: key)
            post(nudge)
        }
    }

    static func post(_ nudge: Nudge) {
        Task {
            let center = UNUserNotificationCenter.current()
            guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return }
            let content = UNMutableNotificationContent()
            content.title = nudge.title
            content.body = nudge.detail
            try? await center.add(UNNotificationRequest(identifier: nudge.kind.rawValue, content: content, trigger: nil))
        }
    }

    /// Any keyboard or pointer input in the last two minutes.
    private static var isUserAtMac: Bool {
        let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
        return idle < 120
    }
}

import Foundation

struct DayScores {
    let day: Date
    var readiness: Int?
    var sleep: Int?
    var activity: Int?
}

/// Everything the panel shows, from one load.
struct Snapshot {
    /// The last seven days, today last.
    let days: [DayScores]
    /// Last night's main sleep.
    let sleepDuration: TimeInterval?
    let restingHeartRate: Int?
    var stress: Stress?
    var battery: Battery?
    var steps: Int?
    /// Today's active calories as a share of Oura's daily target; grows through the day.
    var moveGoal: Double?
    /// Most pressing first; worked out by the store, not read from Oura.
    var nudges: [Nudge] = []
    /// Today's 5-minute activity classes and when they start, for the move nudge.
    var activityClasses: String?
    var activityStart: Date?
    var today: DayScores { days.last! }
}

struct Stress {
    let highSeconds: Int
    /// Oura's verdict so far today: restored, normal or stressful.
    let summary: String?
}

struct Battery {
    let level: Int
    let isCharging: Bool
    var isLow: Bool { level <= 20 && !isCharging }
}

/// Oura API v2: reads the user's collections and turns them into a `Snapshot`.
@MainActor
struct OuraAPI {
    let auth: OuraAuth

    func snapshot() async throws -> Snapshot {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: .now)
        let days = (0..<7).reversed().map { calendar.date(byAdding: .day, value: -$0, to: today)! }
        // end_date is treated as exclusive by some endpoints, so ask one day past today.
        let range = (start: Self.dayString(days[0]), end: Self.dayString(calendar.date(byAdding: .day, value: 1, to: today)!))

        async let readiness: [DailyScore] = fetch("daily_readiness", range)
        async let sleepScores: [DailyScore] = fetch("daily_sleep", range)
        async let activity: [ActivityDay] = fetch("daily_activity", range)
        async let periods: [SleepPeriod] = fetch("sleep", range)
        async let stress: [DailyStress] = fetch("daily_stress", range)
        // Battery needs a scope older sign-ins didn't grant; without it the panel just leaves battery out.
        async let battery: [BatteryLevel]? = fetchBattery()

        func byDay(_ scores: [DailyScore]) -> [String: Int] {
            Dictionary(scores.compactMap { s in s.score.map { (s.day, $0) } }, uniquingKeysWith: { _, last in last })
        }
        let activityDays = try await activity
        let r = byDay(try await readiness), s = byDay(try await sleepScores)
        let a = byDay(activityDays.map { DailyScore(day: $0.day, score: $0.score) })
        let scores = days.map { day in
            let key = Self.dayString(day)
            return DayScores(day: day, readiness: r[key], sleep: s[key], activity: a[key])
        }

        let todayKey = Self.dayString(today)
        // Last night is the main sleep that ended today; naps and short rests don't count.
        let lastNight = try await periods
            .filter { $0.day == todayKey && $0.type != "deleted" }
            .max { ($0.type == "long_sleep" ? 1 : 0, $0.total_sleep_duration ?? 0) < ($1.type == "long_sleep" ? 1 : 0, $1.total_sleep_duration ?? 0) }
        let todayStress = try await stress.first { $0.day == todayKey }.flatMap { s in
            s.stress_high.map { Stress(highSeconds: $0, summary: s.day_summary) }
        }
        let latestBattery = await battery?.max { $0.timestamp < $1.timestamp }.map {
            Battery(level: $0.level, isCharging: $0.charging == true || $0.in_charger == true)
        }
        let todayActivity = activityDays.first { $0.day == todayKey }
        return Snapshot(
            days: scores,
            sleepDuration: lastNight?.total_sleep_duration.map(TimeInterval.init),
            restingHeartRate: lastNight?.lowest_heart_rate,
            stress: todayStress,
            battery: latestBattery,
            steps: todayActivity?.steps,
            moveGoal: todayActivity.flatMap { a in a.target_calories.flatMap { $0 > 0 ? Double(a.active_calories ?? 0) / Double($0) : nil } },
            activityClasses: todayActivity?.class_5_min,
            activityStart: todayActivity.flatMap { Self.parseDate($0.timestamp) })
    }

    private func fetchBattery() async -> [BatteryLevel]? {
        do {
            return try await fetch("ring_battery_level", query: [.init(name: "latest", value: "true")])
        } catch {
            NSLog("RingStatus battery unavailable: %@", String(describing: error))
            return nil
        }
    }

    private func fetch<T: Decodable>(_ collection: String, _ range: (start: String, end: String)) async throws -> [T] {
        try await fetch(collection, query: [.init(name: "start_date", value: range.start), .init(name: "end_date", value: range.end)])
    }

    private func fetch<T: Decodable>(_ collection: String, query: [URLQueryItem]) async throws -> [T] {
        var url = URLComponents(string: "https://api.ouraring.com/v2/usercollection/\(collection)")!
        url.queryItems = query
        var request = URLRequest(url: url.url!)
        request.setValue("Bearer \(try await auth.accessToken())", forHTTPHeaderField: "Authorization")
        let data: Data
        do {
            data = try await OuraAuth.send(request)
        } catch OuraError.http(401) {
            request.setValue("Bearer \(try await auth.accessToken(forceRefresh: true))", forHTTPHeaderField: "Authorization")
            data = try await OuraAuth.send(request)
        }
        return try JSONDecoder().decode(Page<T>.self, from: data).data
    }

    private static func dayString(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }

    private static func parseDate(_ text: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: text) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: text)
    }
}

private struct DailyScore: Decodable {
    let day: String
    let score: Int?
}

private struct SleepPeriod: Decodable {
    let day: String
    let type: String?
    let total_sleep_duration: Int?
    let lowest_heart_rate: Int?
}

private struct ActivityDay: Decodable {
    let day: String
    let score: Int?
    let steps: Int?
    let active_calories: Int?
    let target_calories: Int?
    let timestamp: String
    let class_5_min: String?
}

private struct DailyStress: Decodable {
    let day: String
    let stress_high: Int?
    let day_summary: String?
}

private struct BatteryLevel: Decodable {
    let timestamp: String
    let level: Int
    let charging: Bool?
    let in_charger: Bool?
}

private struct Page<T: Decodable>: Decodable {
    let data: [T]
}

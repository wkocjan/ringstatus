import Foundation

struct DayScores {
    let day: Date
    var readiness: Int?
    var sleep: Int?
    var activity: Int?
    /// The main sleep that ended this day, and the lowest heart rate in it.
    var sleepDuration: TimeInterval?
    var restingHeartRate: Int?
    /// The night's difference from the user's usual temperature, in °C.
    var temperatureDeviation: Double?
    var steps: Int?
    /// Active calories as a share of Oura's daily target; grows through the day.
    var moveGoal: Double?
    var stress: Stress?
}

/// Everything the panel shows, from one load.
struct Snapshot {
    /// The last fourteen days, today last.
    let days: [DayScores]
    /// The last seven, for the scores.
    var week: [DayScores] { days.suffix(7) }
    var battery: Battery?
    /// Most pressing first; worked out by the store, not read from Oura.
    var nudges: [Nudge] = []
    /// Today's 5-minute activity classes and when they start, for the move nudge.
    var activityClasses: String?
    var activityStart: Date?
    /// Oura's Rest Mode is on, so there is no activity score and moving isn't asked for.
    var isResting = false
    var today: DayScores { days.last! }
    var stress: Stress? { today.stress }
}

struct Stress {
    let highSeconds: Int
    /// Oura's verdict on the day, so far when it's today: restored, normal or stressful.
    let summary: String?
}

struct Battery {
    let level: Int
    let isCharging: Bool
    var readAt: Date?
    var isLow: Bool { level <= 20 && !isCharging }
}

/// Oura API v2: reads the user's collections and turns them into a `Snapshot`.
@MainActor
struct OuraAPI {
    let auth: OuraAuth

    func snapshot() async throws -> Snapshot {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: .now)
        let days = (0..<14).reversed().map { calendar.date(byAdding: .day, value: -$0, to: today)! }
        // end_date is treated as exclusive by some endpoints, so ask one day past today.
        let range = (start: Self.dayString(days[0]), end: Self.dayString(calendar.date(byAdding: .day, value: 1, to: today)!))

        async let readiness: [ReadinessDay] = fetch("daily_readiness", range)
        async let sleepScores: [DailyScore] = fetch("daily_sleep", range)
        async let activity: [ActivityDay] = fetch("daily_activity", range)
        async let periods: [SleepPeriod] = fetch("sleep", range)
        async let stress: [DailyStress] = fetch("daily_stress", range)
        // Battery needs a scope older sign-ins didn't grant; without it the panel just leaves battery out.
        async let battery: [BatteryLevel]? = fetchBattery()

        let activityDays = try await activity
        let readinessDays = try await readiness
        let sleepDays = try await sleepScores
        let sleepPeriods = try await periods
        let stressDays = try await stress
        let scores = days.map { day in
            let key = Self.dayString(day)
            // Naps and short rests don't count as the night.
            let night = sleepPeriods
                .filter { $0.day == key && $0.type == "long_sleep" }
                .max { ($0.total_sleep_duration ?? 0) < ($1.total_sleep_duration ?? 0) }
            let active = activityDays.first { $0.day == key }
            return DayScores(
                day: day,
                readiness: readinessDays.last { $0.day == key && $0.score != nil }?.score,
                sleep: sleepDays.last { $0.day == key && $0.score != nil }?.score,
                activity: activityDays.last { $0.day == key && $0.score != nil }?.score,
                sleepDuration: night?.total_sleep_duration.map(TimeInterval.init),
                restingHeartRate: night?.lowest_heart_rate,
                temperatureDeviation: readinessDays.last { $0.day == key }?.temperature_deviation,
                steps: active?.steps,
                moveGoal: active.flatMap { a in a.target_calories.flatMap { $0 > 0 ? Double(a.active_calories ?? 0) / Double($0) : nil } },
                stress: stressDays.first { $0.day == key }.flatMap { s in
                    s.stress_high.map { Stress(highSeconds: $0, summary: s.day_summary) }
                })
        }

        let todayKey = Self.dayString(today)
        let latestBattery = await battery?.max { $0.timestamp < $1.timestamp }.map {
            Battery(level: $0.level, isCharging: $0.charging == true || $0.in_charger == true, readAt: RingHistory.timestamp($0.timestamp))
        }
        let todayActivity = activityDays.first { $0.day == todayKey }
        // After the rest, so a refusal here can only mean Rest Mode itself, never an expired token.
        // A period can have started long before the fourteen days.
        let restModePeriods = try await optional("rest_mode_period") {
            try await documents("rest_mode_period", from: Self.dayString(calendar.date(byAdding: .year, value: -1, to: today)!), to: range.end, retriesUnauthorized: false)
        }
        return Snapshot(
            days: scores,
            battery: latestBattery,
            activityClasses: todayActivity?.class_5_min,
            activityStart: todayActivity.flatMap { RingHistory.timestamp($0.timestamp) },
            isResting: Self.isResting(restModePeriods ?? []))
    }

    /// Whether the latest Rest Mode period is still open.
    nonisolated static func isResting(_ periods: [RingHistory.Document], now: Date = .now) -> Bool {
        let today = RingHistory.day(now)
        let latest = periods
            .filter { ($0["start_day"] as? String).map { $0 <= today } ?? false }
            .max { startOrder($0) < startOrder($1) }
        guard let latest else { return false }
        if let end = (latest["end_time"] as? String).flatMap(RingHistory.timestamp) { return end > now }
        guard let endDay = latest["end_day"] as? String else { return true }
        return endDay > today
    }

    /// Two periods can start on the same day; the day comes first, as the time may be missing.
    nonisolated private static func startOrder(_ period: RingHistory.Document) -> (String, Date) {
        (period["start_day"] as? String ?? "", (period["start_time"] as? String).flatMap(RingHistory.timestamp) ?? .distantPast)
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
        try await fetch(collection, query: Self.dates(from: range.start, to: range.end))
    }

    private static func dates(from start: String, to end: String) -> [URLQueryItem] {
        [.init(name: "start_date", value: start), .init(name: "end_date", value: end)]
    }

    /// Raw documents for the MCP server's history, by their key in a saved day, and the keys that failed but may load later.
    /// `only` limits it to those optional collections.
    func history(from start: String, to end: String, only: Set<String>? = nil) async throws -> (documents: [String: [RingHistory.Document]], failed: Set<String>) {
        var fetched: [String: [RingHistory.Document]] = [:]
        var failed: Set<String> = []
        if only == nil {
            for (collection, key) in RingHistory.collections {
                fetched[key] = try await documents(collection, from: start, to: end)
            }
        }
        for (collection, key) in RingHistory.optionalCollections.merging(["heartrate": "heart_rate"], uniquingKeysWith: { $1 }) where only?.contains(key) != false {
            fetched[key] = try await optional(collection) {
                if key == "heart_rate" { return try await heartRate(from: start) }
                return try await documents(collection, from: start, to: end, retriesUnauthorized: false)
            }
            if fetched[key] == nil, !Self.refused.contains(collection) { failed.insert(key) }
        }
        return (fetched, failed)
    }

    /// Nil when the collection can't be loaded, so one failing endpoint doesn't cost the rest of the history.
    private func optional(_ collection: String, load: () async throws -> [RingHistory.Document]) async throws -> [RingHistory.Document]? {
        guard !Self.refused.contains(collection) else { return nil }
        do {
            return try await load()
        } catch {
            try Task.checkCancellation()
            NSLog("RingStatus %@ unavailable: %@", collection, String(describing: error))
            if case OuraError.http(let status) = error, [400, 401, 403, 404].contains(status) { Self.refused.insert(collection) }
            return nil
        }
    }

    /// Optional collections Oura refused since launch, so they aren't asked for on every refresh.
    private static var refused: Set<String> = []
    static func forgetRefusals() { refused = [] }

    private func documents(_ collection: String, from start: String, to end: String, retriesUnauthorized: Bool = true) async throws -> [RingHistory.Document] {
        try await pages(collection, Self.dates(from: start, to: end), retriesUnauthorized: retriesUnauthorized).flatMap { page in
            guard let page = try JSONSerialization.jsonObject(with: page) as? RingHistory.Document,
                  let items = page["data"] as? [RingHistory.Document]
            else { throw CocoaError(.coderReadCorrupt) }
            return items
        }
    }

    /// Samples come every few minutes, so they are asked for a month at a time and averaged off the main thread.
    private func heartRate(from start: String) async throws -> [RingHistory.Document] {
        var pages: [Data] = []
        for month in RingHistory.months(from: RingHistory.date(start)!, to: .now) {
            let range = [URLQueryItem(name: "start_datetime", value: month.start.ISO8601Format()), URLQueryItem(name: "end_datetime", value: month.end.ISO8601Format())]
            pages += try await self.pages("heartrate", range, retriesUnauthorized: false)
        }
        let samples = pages
        let averages = try await Task.detached { try RingHistory.heartRateAverages(samples) }.value
        return averages.map { ["day": $0.key, "average_bpm_15_min": $0.value.map { $0 as Any? ?? NSNull() }] }
    }

    private func pages(_ collection: String, _ range: [URLQueryItem], retriesUnauthorized: Bool) async throws -> [Data] {
        struct Next: Decodable { let next_token: String? }
        var pages: [Data] = []
        var nextToken: String?
        repeat {
            let query = range + (nextToken.map { [URLQueryItem(name: "next_token", value: $0)] } ?? [])
            let data = try await load(collection, query: query, retriesUnauthorized: retriesUnauthorized)
            pages.append(data)
            nextToken = try JSONDecoder().decode(Next.self, from: data).next_token
        } while nextToken != nil
        return pages
    }

    private func fetch<T: Decodable>(_ collection: String, query: [URLQueryItem]) async throws -> [T] {
        try JSONDecoder().decode(Page<T>.self, from: await load(collection, query: query)).data
    }

    private func load(_ collection: String, query: [URLQueryItem], retriesUnauthorized: Bool = true) async throws -> Data {
        var url = URLComponents(string: "https://api.ouraring.com/v2/usercollection/\(collection)")!
        url.queryItems = query
        var request = URLRequest(url: url.url!)
        let token = try await auth.accessToken()
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        do {
            return try await OuraAuth.send(request)
        } catch OuraError.http(401) where retriesUnauthorized {
            request.setValue("Bearer \(try await auth.accessToken(replacing: token))", forHTTPHeaderField: "Authorization")
            return try await OuraAuth.send(request)
        }
    }

    private static func dayString(_ date: Date) -> String { RingHistory.day(date) }
}

private struct DailyScore: Decodable {
    let day: String
    let score: Int?
}

private struct ReadinessDay: Decodable {
    let day: String
    let score: Int?
    let temperature_deviation: Double?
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

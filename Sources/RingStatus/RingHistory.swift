import Foundation

/// Up to 90 days of Oura documents by day, saved for the MCP server's history tools.
enum RingHistory {
    typealias Document = [String: Any]

    static let length = 90
    static let file = AIConnect.dataFile.deletingLastPathComponent().appending(path: "ring-history.json")

    /// Oura collection → its key in a saved day. Every sign-in can read these.
    static let collections = [
        "daily_readiness": "readiness", "daily_sleep": "sleep", "daily_activity": "activity",
        "daily_stress": "stress", "sleep": "sleep_periods",
    ]
    /// Not every sign-in or ring has these; they're left out when Oura refuses them.
    static let optionalCollections = [
        "daily_resilience": "resilience", "sleep_time": "recommended_bedtime", "daily_spo2": "blood_oxygen",
        "daily_cardiovascular_age": "cardiovascular_age", "vO2_max": "vo2_max",
        "workout": "workouts", "enhanced_tag": "tags", "session": "sessions",
    ]
    /// Collections with any number of documents a day.
    private static let lists: Set = ["sleep_periods", "workouts", "tags", "sessions"]

    struct Saved {
        let updatedAt: Date
        var days: [String: Document]
        /// Keys of optional collections whose 90 days failed to load; the next load tries them again.
        var incomplete: Set<String> = []
    }

    // MARK: Saving

    static func load() -> Saved? {
        guard let data = try? Data(contentsOf: file),
              let root = try? JSONSerialization.jsonObject(with: data) as? Document,
              let updatedAt = (root["updated_at"] as? String).flatMap({ try? Date($0, strategy: .iso8601) }),
              let days = root["days"] as? [String: Document]
        else { return nil }
        return Saved(updatedAt: updatedAt, days: days, incomplete: Set(root["incomplete"] as? [String] ?? []))
    }

    static func save(_ saved: Saved) throws {
        let root: Document = ["updated_at": saved.updatedAt.ISO8601Format(), "days": saved.days, "incomplete": saved.incomplete.sorted()]
        try AIConnect.write(JSONSerialization.data(withJSONObject: root), to: file)
    }

    /// Replaces the fetched collections from `start` on, keeps the ones that weren't fetched, and drops days before `oldest`.
    static func merge(_ fetched: [String: [Document]], into days: [String: Document], from start: String, oldest: String) -> [String: Document] {
        var merged = days.filter { $0.key >= oldest }
        for (day, saved) in merged where day >= start {
            let kept = saved.filter { fetched[$0.key] == nil }
            merged[day] = kept.isEmpty ? nil : kept
        }
        for (key, documents) in fetched {
            for document in documents {
                guard let day = (document["day"] ?? document["start_day"]) as? String, day >= start, document["type"] as? String != "deleted" else { continue }
                let cleaned = clean(document)
                if lists.contains(key) {
                    merged[day, default: [:]][key] = (merged[day]?[key] as? [Document] ?? []) + [cleaned]
                } else {
                    merged[day, default: [:]][key] = cleaned
                }
            }
        }
        return merged
    }

    /// Internal IDs, and series too long to be worth reading.
    private static let dropped: Set = [
        "id", "ring_id", "day", "version", "sleep_algorithm_version", "sleep_analysis_reason", "app_sleep_phase_5_min",
        "sleep_phase_30_sec", "movement_30_sec", "met", "period", "low_battery_alert",
        "start_day", "motion_count",
    ]
    private static let seconds: Set = [
        "awake_time", "deep_sleep_duration", "light_sleep_duration", "rem_sleep_duration", "total_sleep_duration", "time_in_bed", "latency",
        "high_activity_time", "medium_activity_time", "low_activity_time", "non_wear_time", "resting_time", "sedentary_time",
        "stress_high", "recovery_high",
    ]

    /// Drops what no one asks about and turns seconds into minutes, with the unit in the name.
    static func clean(_ document: Document) -> Document {
        var result: Document = [:]
        for (key, value) in document where !dropped.contains(key) && !(value is NSNull) {
            if seconds.contains(key), let value = (value as? NSNumber)?.doubleValue {
                result["\(key)_minutes"] = Int((value / 60).rounded())
            } else if let nested = value as? Document {
                result[key] = nested.filter { !($0.value is NSNull) }
            } else {
                result[key] = value
            }
        }
        return result
    }

    /// Back-to-back ranges of at most 30 days.
    static func months(from start: Date, to end: Date) -> [DateInterval] {
        stride(from: start, to: end, by: 30 * 86_400).map { DateInterval(start: $0, end: min($0.addingTimeInterval(30 * 86_400), end)) }
    }

    /// Average heart rate for every 15 minutes of each local day, from midnight; nil where the ring has no samples.
    static func heartRateAverages(_ pages: [Data]) throws -> [String: [Int?]] {
        struct Page: Decodable {
            struct Sample: Decodable {
                let bpm: Int
                let timestamp: String
            }
            let data: [Sample]
        }
        var totals: [Date: [(sum: Int, count: Int)]] = [:]
        let calendar = Calendar.current
        for page in pages {
            for sample in try JSONDecoder().decode(Page.self, from: page).data {
                guard let date = timestamp(sample.timestamp) else { continue }
                let time = calendar.dateComponents([.hour, .minute], from: date)
                let slot = time.hour! * 4 + time.minute! / 15
                var day = totals[calendar.startOfDay(for: date)] ?? Array(repeating: (0, 0), count: 96)
                day[slot] = (day[slot].sum + sample.bpm, day[slot].count + 1)
                totals[calendar.startOfDay(for: date)] = day
            }
        }
        return Dictionary(uniqueKeysWithValues: totals.map { date, slots in
            (day(date), slots.map { $0.count == 0 ? nil : $0.sum / $0.count })
        })
    }

    // MARK: Reading

    /// One short row per day, for trends.
    static func row(_ day: String, _ saved: Document) -> Document {
        func value(_ collection: String, _ key: String) -> Any? { (saved[collection] as? Document)?[key] }
        let night = (saved["sleep_periods"] as? [Document] ?? [])
            .filter { $0["type"] as? String == "long_sleep" }
            .max { minutesAsleep($0) < minutesAsleep($1) }
        let workouts = (saved["workouts"] as? [Document] ?? []).compactMap { $0["activity"] as? String }
        let tags = (saved["tags"] as? [Document] ?? []).compactMap { ($0["custom_name"] ?? $0["tag_type_code"]) as? String }
        let row: [String: Any?] = [
            "day": day,
            "readiness_score": value("readiness", "score"),
            "sleep_score": value("sleep", "score"),
            "activity_score": value("activity", "score"),
            "temperature_deviation_c": value("readiness", "temperature_deviation"),
            "sleep_minutes": night?["total_sleep_duration_minutes"],
            "deep_sleep_minutes": night?["deep_sleep_duration_minutes"],
            "rem_sleep_minutes": night?["rem_sleep_duration_minutes"],
            "sleep_efficiency_percent": night?["efficiency"],
            "bedtime_start": localMinute(night?["bedtime_start"]),
            "bedtime_end": localMinute(night?["bedtime_end"]),
            "average_sleeping_heart_rate": night?["average_heart_rate"],
            "average_breaths_per_minute": night?["average_breath"],
            "average_blood_oxygen_percent": (value("blood_oxygen", "spo2_percentage") as? Document)?["average"],
            "average_hrv_ms": night?["average_hrv"],
            "lowest_heart_rate": night?["lowest_heart_rate"],
            "steps": value("activity", "steps"),
            "workouts": workouts.isEmpty ? nil : workouts,
            "tags": tags.isEmpty ? nil : tags,
            "high_stress_minutes": value("stress", "stress_high_minutes"),
            "high_recovery_minutes": value("stress", "recovery_high_minutes"),
        ]
        return row.compactMapValues { $0 }
    }

    /// "2026-12-20T00:44:29.000+01:00" → "2026-12-20T00:44"
    private static func localMinute(_ timestamp: Any?) -> String? { (timestamp as? String).map { String($0.prefix(16)) } }

    private static func minutesAsleep(_ period: Document) -> Int { period["total_sleep_duration_minutes"] as? Int ?? 0 }

    // Safe to share: ISO8601DateFormatter is thread-safe and these never change.
    nonisolated(unsafe) private static let wholeSeconds = ISO8601DateFormatter()
    nonisolated(unsafe) private static let withFractions = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    /// Oura's timestamps come with and without fractions of a second.
    static func timestamp(_ text: String) -> Date? {
        withFractions.date(from: text) ?? wholeSeconds.date(from: text)
    }

    /// Oura's day format. Nil unless it's a real calendar day.
    static func date(_ day: String) -> Date? {
        guard let date = formatter.date(from: day), formatter.string(from: date) == day else { return nil }
        return date
    }

    static func day(_ date: Date) -> String { formatter.string(from: date) }

    static func day(_ date: Date, adding days: Int) -> String {
        day(Calendar(identifier: .gregorian).date(byAdding: .day, value: days, to: date)!)
    }

    private static var formatter: DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }
}

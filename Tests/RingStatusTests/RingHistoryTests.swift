import Foundation
import Testing
@testable import RingStatus

@Suite struct RingHistoryTests {
    @Test func cleanTurnsSecondsIntoMinutesAndDropsNoise() {
        let cleaned = RingHistory.clean(["id": "x", "day": "2026-12-20", "total_sleep_duration": 27_000, "average_hrv": 41,
                                         "movement_30_sec": "111", "average_breath": NSNull(), "contributors": ["timing": 80, "latency": NSNull()]])
        #expect(Set(cleaned.keys) == ["total_sleep_duration_minutes", "average_hrv", "contributors"])
        #expect(cleaned["total_sleep_duration_minutes"] as? Int == 450)
        #expect((cleaned["contributors"] as? [String: Any])?.keys.sorted() == ["timing"])
    }

    @Test func mergeReplacesFetchedDaysAndDropsOldOnes() {
        let old: [String: [String: Any]] = [
            "2026-09-01": ["sleep": ["score": 1]], "2026-12-10": ["sleep": ["score": 2]],
            "2026-12-20": ["sleep": ["score": 3], "sleep_periods": [["type": "long_sleep"]]],
        ]
        let fetched: [String: [[String: Any]]] = [
            "sleep": [["day": "2026-12-20", "score": 70]],
            "sleep_periods": [["day": "2026-12-20", "type": "long_sleep"], ["day": "2026-12-20", "type": "late_nap"], ["day": "2026-12-20", "type": "deleted"]],
        ]
        let merged = RingHistory.merge(fetched, into: old, from: "2026-12-15", oldest: "2026-09-23")
        #expect(merged.keys.sorted() == ["2026-12-10", "2026-12-20"])
        #expect((merged["2026-12-20"]?["sleep"] as? [String: Any])?["score"] as? Int == 70)
        #expect((merged["2026-12-20"]?["sleep_periods"] as? [Any])?.count == 2)
    }

    @Test func mergeKeepsCollectionsThatFailedToLoad() {
        let old: [String: [String: Any]] = ["2026-12-20": ["sleep": ["score": 3], "resilience": ["level": "solid"]]]
        let merged = RingHistory.merge(["sleep": [["day": "2026-12-20", "score": 70]]], into: old, from: "2026-12-15", oldest: "2026-09-23")
        #expect((merged["2026-12-20"]?["sleep"] as? [String: Any])?["score"] as? Int == 70)
        #expect((merged["2026-12-20"]?["resilience"] as? [String: Any])?["level"] as? String == "solid")
    }

    @Test func mergeKeepsEveryWorkoutAndTag() {
        let merged = RingHistory.merge([
            "workouts": [["day": "2026-12-20", "activity": "running"], ["day": "2026-12-20", "activity": "cycling"]],
            "tags": [["start_day": "2026-12-20", "tag_type_code": "tag_generic_alcohol"], ["start_day": "2026-12-20", "tag_type_code": "custom", "custom_name": "Late meal"]],
        ], into: [:], from: "2026-12-15", oldest: "2026-09-23")
        let row = RingHistory.row("2026-12-20", merged["2026-12-20"]!)
        #expect(row["workouts"] as? [String] == ["running", "cycling"])
        #expect(row["tags"] as? [String] == ["tag_generic_alcohol", "Late meal"])
    }

    @Test func monthsCoverTheWholeRangeOnce() {
        let start = Date(timeIntervalSince1970: 0)
        let months = RingHistory.months(from: start, to: start.addingTimeInterval(89.5 * 86_400))
        #expect(months.count == 3)
        #expect(months.last?.end == start.addingTimeInterval(89.5 * 86_400))
        #expect(months[1].start == months[0].end)
        #expect(RingHistory.months(from: start, to: start).isEmpty)
    }

    @Test func heartRateIsAveragedPerQuarterHour() throws {
        let noon = RingHistory.date("2026-12-20")!.addingTimeInterval(12 * 3600)
        let samples = [(0.0, 60), (300, 70), (900, 90)].map { "{\"bpm\":\($0.1),\"timestamp\":\"\(noon.addingTimeInterval($0.0).ISO8601Format())\"}" }
        let day = try #require(RingHistory.heartRateAverages([Data("{\"data\":[\(samples.joined(separator: ","))]}".utf8)])["2026-12-20"])
        #expect(day.count == 96)
        #expect(day[48] == 65)
        #expect(day[49] == 90)
        #expect(day[50] == nil)
    }

    @Test func rowUsesTheMainSleep() {
        let row = RingHistory.row("2026-12-20", ["sleep_periods": [
            ["type": "late_nap", "total_sleep_duration_minutes": 600, "average_hrv": 1],
            ["type": "long_sleep", "total_sleep_duration_minutes": 420, "average_hrv": 40],
        ]])
        #expect(row["sleep_minutes"] as? Int == 420)
        #expect(row["average_hrv_ms"] as? Int == 40)
        #expect(row["steps"] == nil)
    }
}

@Suite struct HistoryToolTests {
    let now = RingHistory.date("2026-12-21")!.addingTimeInterval(12 * 3600)

    func call(_ tool: String, _ arguments: [String: Any], saved: Bool = true) -> (text: String, isError: Bool) {
        let days = Dictionary(uniqueKeysWithValues: (0..<90).map { (RingHistory.day(now, adding: -$0), ["sleep": ["score": 100 - $0]] as [String: Any]) })
        let reply = MCPServer.respond(to: ["id": 1, "method": "tools/call", "params": ["name": tool, "arguments": arguments]], now: now,
                                      history: { saved ? .init(updatedAt: now, days: days) : nil })
        let result = reply?["result"] as? [String: Any]
        return ((result?["content"] as? [[String: Any]])?.first?["text"] as? String ?? "", result?["isError"] as? Bool ?? false)
    }

    @Test func historyDefaultsToTwoWeeks() {
        let rows = call("get_ring_history", [:]).text.split(separator: "\n").dropFirst()
        #expect(rows.count == 14)
        #expect(rows.first?.contains("2026-12-08") == true)
        #expect(rows.last?.contains("2026-12-21") == true)
    }

    @Test func daysOlderThanTheWindowAreNotServed() {
        let reply = MCPServer.respond(to: ["id": 1, "method": "tools/call", "params": ["name": "get_ring_day", "arguments": ["day": "2026-09-22"]]], now: now,
                                      history: { .init(updatedAt: now, days: ["2026-09-22": [:], "2026-09-23": [:]]) })
        let text = ((reply?["result"] as? [String: Any])?["content"] as? [[String: Any]])?.first?["text"] as? String
        #expect(text?.contains("Saved days: 2026-09-23") == true)
        #expect(text?.contains("Nothing saved for 2026-09-22") == true)
    }

    @Test func missingSleepTodayIsExplained() {
        let slots: [Any] = (0..<96).map { $0 <= 57 ? 60 as Any : NSNull() }
        func text(_ today: [String: Any], _ day: String) -> String {
            let reply = MCPServer.respond(to: ["id": 1, "method": "tools/call", "params": ["name": "get_ring_day", "arguments": ["day": day]]], now: now,
                                          history: { .init(updatedAt: now, days: ["2026-12-20": [:], "2026-12-21": today]) })
            return (((reply?["result"] as? [String: Any])?["content"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
        }
        #expect(text(["heart_rate": ["average_bpm_15_min": slots]], "2026-12-21").contains("last measured around 14:15"))
        #expect(!text(["sleep": ["score": 80]], "2026-12-21").contains("no sleep"))
        #expect(!text([:], "2026-12-20").contains("no sleep"))
    }

    @Test func numbersAreRoundedToTwoDecimals() throws {
        let value = MCPServer.rounded(["a": 0.06, "b": [96.701999999999998], "c": 3, "d": true])
        let json = try JSONSerialization.data(withJSONObject: value, options: .sortedKeys)
        #expect(String(decoding: json, as: UTF8.self) == "{\"a\":0.06,\"b\":[96.7],\"c\":3,\"d\":true}")
    }

    @Test func historyTakesARange() {
        let reply = call("get_ring_history", ["start_date": "2026-12-01", "end_date": "2026-12-03"])
        #expect(!reply.isError)
        #expect(reply.text.split(separator: "\n").count == 4)
    }

    @Test func dayReturnsOneDay() {
        let reply = call("get_ring_day", ["day": "2026-12-20"])
        #expect(!reply.isError)
        #expect(reply.text.contains("\"score\":99"))
    }

    @Test func badArgumentsAreExplained() {
        let bad: [(String, [String: Any], String)] = [
            ("get_ring_day", [:], "needs day"),
            ("get_ring_day", ["day": "2026-02-30"], "real date"),
            ("get_ring_day", ["day": 20], "real date"),
            ("get_ring_day", ["day": "2020-01-01"], "Nothing saved"),
            ("get_ring_day", ["date": "2026-12-20"], "takes only day"),
            ("get_ring_history", ["start_date": "2026-12-20", "end_date": "2026-12-01"], "must not be after"),
            ("get_ring_status", ["day": "2026-12-20"], "takes no arguments"),
        ]
        for (tool, arguments, expected) in bad {
            let reply = call(tool, arguments)
            #expect(reply.isError)
            #expect(reply.text.contains(expected))
        }
    }

    @Test func noHistoryYetIsAnError() {
        #expect(call("get_ring_history", [:], saved: false).isError)
    }

    @Test func readsTimestampsWithAndWithoutFractions() {
        let expected = Date(timeIntervalSince1970: 1_797_908_400)
        #expect(RingHistory.timestamp("2026-12-22T04:00:00.000+01:00") == expected)
        #expect(RingHistory.timestamp("2026-12-22T04:00:00+01:00") == expected)
        #expect(RingHistory.timestamp("2026-12-22T03:00:00Z") == expected)
        #expect(RingHistory.timestamp("today") == nil)
    }
}

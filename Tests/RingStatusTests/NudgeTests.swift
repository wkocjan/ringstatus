import Foundation
import Testing
@testable import RingStatus

@Suite struct StillnessTests {
    @Test(arguments: [
        ("2222222222", 50),
        ("2222224", 0),
        ("22223322", 10),
        ("22220222", 15),
        ("1111", 20),
        ("333222222222322222232221", 105),
    ])
    func minutesSinceLastBreak(classes: String, minutes: Int) {
        #expect(Nudge.stillBlocks(in: classes) * 5 == minutes)
    }
}

@Suite struct BreatheTests {
    let now: Double = 100_000

    @Test func oneStressBlockInAnHourIsNoise() {
        let samples = [[now - 3600, 15 * 60.0]]
        #expect(StressHistory.nudge(highSeconds: 30 * 60, samples: samples, now: now) == nil)
    }

    @Test func twoStressBlocksInAnHourNudge() {
        let samples = [[now - 3600, 15 * 60.0]]
        #expect(StressHistory.nudge(highSeconds: 45 * 60, samples: samples, now: now) == .breathe(minutes: 30))
    }

    @Test func comparesWithTheOldestSampleFromTheLastHour() {
        let samples = [[now - 7200, 0.0], [now - 3000, 30 * 60.0], [now - 600, 30 * 60.0]]
        #expect(StressHistory.nudge(highSeconds: 45 * 60, samples: samples, now: now) == nil)
    }

    @Test func stressFromBeforeAGapIsNotThisHours() {
        let samples = [[now - 3 * 3600 + 60, 0.0]]
        #expect(StressHistory.nudge(highSeconds: 60 * 60, samples: samples, now: now) == nil)
    }

    @Test func noHistoryNoNudge() {
        #expect(StressHistory.nudge(highSeconds: 90 * 60, samples: [], now: now) == nil)
    }
}

@Suite struct FormatTests {
    @Test func duration() {
        #expect(Format.duration(minutes: 45) == "45 min")
        #expect(Format.duration(minutes: 462) == "7h 42m")
    }

    @Test func countdown() {
        #expect(Format.countdown(65) == "1:05")
        #expect(Format.countdown(27.2) == "0:28")
    }
}

@Suite struct StillnessTimingTests {
    let start = Date(timeIntervalSince1970: 1_000_000)
    let classes = String(repeating: "2", count: 12)

    @Test func recentDataNudges() {
        let now = start.addingTimeInterval(12 * 300 + 5 * 60)
        #expect(Nudge.stillness(classes: classes, start: start, now: now) == .move(minutes: 60))
    }

    @Test func staleDataIsIgnored() {
        let now = start.addingTimeInterval(12 * 300 + 25 * 60)
        #expect(Nudge.stillness(classes: classes, start: start, now: now) == nil)
    }

    @Test func dataFromTheFutureIsIgnored() {
        let now = start.addingTimeInterval(12 * 300 - 30 * 60)
        #expect(Nudge.stillness(classes: classes, start: start, now: now) == nil)
    }
}

@Suite struct TokenRefreshTests {
    func body(_ error: String) -> Data { Data(#"{"error": "\#(error)"}"#.utf8) }

    @Test func refusedRefreshTokenSignsOut() {
        #expect(OuraAuth.isRevokedRefresh(grant: "refresh_token", body: body("invalid_grant")))
        #expect(OuraAuth.isRevokedRefresh(grant: "refresh_token", body: body("invalid_request")))
    }

    @Test func relayOrClientErrorsKeepTheSignIn() {
        #expect(!OuraAuth.isRevokedRefresh(grant: "refresh_token", body: body("invalid_client")))
        #expect(!OuraAuth.isRevokedRefresh(grant: "refresh_token", body: Data("<html>Bad gateway</html>".utf8)))
        #expect(!OuraAuth.isRevokedRefresh(grant: "refresh_token", body: Data()))
        #expect(!OuraAuth.isRevokedRefresh(grant: "authorization_code", body: body("invalid_grant")))
    }
}

@Suite struct FreshnessTests {
    let now = Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: .now)!

    @Test func recentLoadIsCurrent() {
        #expect(OuraStore.isCurrent(now.addingTimeInterval(-60), now: now))
    }

    @Test func oldLoadIsNotCurrent() {
        #expect(!OuraStore.isCurrent(now.addingTimeInterval(-10 * 60), now: now))
    }

    @Test func loadFromTheFutureIsNotCurrent() {
        #expect(!OuraStore.isCurrent(now.addingTimeInterval(60), now: now))
    }

    @Test func loadBeforeMidnightIsNotCurrentAfterIt() {
        let midnight = Calendar.current.startOfDay(for: now)
        #expect(!OuraStore.isCurrent(midnight.addingTimeInterval(-60), now: midnight.addingTimeInterval(60)))
    }
}

@Suite struct TemperatureTests {
    @Test func showsTheDifferenceWithItsSign() {
        #expect(Format.temperature(0.3, unit: .celsius) == "+0.3 °C")
        #expect(Format.temperature(-0.12, unit: .celsius) == "−0.1 °C")
        #expect(Format.temperature(-0.02, unit: .celsius) == "0.0 °C")
    }

    @Test func convertsDifferencesToFahrenheit() {
        #expect(Format.temperature(0.5, unit: .fahrenheit) == "+0.9 °F")
    }
}

@Suite struct DaysChartTests {
    func chart(_ values: [Double?], _ style: DaysChart.Style = .bars) -> DaysChart {
        DaysChart(days: values.map { _ in .now }, values: values, color: .teal, style: style, label: { "\($0)" })
    }

    @Test func barsStartAtZero() {
        #expect(chart([50, 100]).scale.base == 0)
        #expect(chart([50, nil, 100]).scale.heights == [0.5, nil, 1])
    }

    @Test func negativeBarsHangFromZero() {
        let scale = chart([-1, 3]).scale
        #expect(scale.base == 0.25)
        #expect(scale.heights == [0, 1])
    }

    @Test func lineUsesTheRangeOfItsValues() {
        #expect(chart([50, 52, 54], .line).scale.heights == [0, 0.5, 1])
        #expect(chart([52, 52], .line).scale.heights == [0.5, 0.5])
    }

    @Test func allZerosDrawAtTheBaseline() {
        #expect(chart([0, 0]).scale.heights == [0, 0])
    }

    @Test func oneDayIsNotAChart() {
        #expect(!chart([nil, 52]).isWorthShowing)
        #expect(chart([51, 52]).isWorthShowing)
    }
}

@Suite struct LowBatteryTests {
    let now = Date(timeIntervalSince1970: 1_000_000)
    func nudge(_ level: Int, charging: Bool = false, hoursAgo: Double = 1) -> Nudge? {
        Nudge.lowBattery(Battery(level: level, isCharging: charging, readAt: now.addingTimeInterval(-hoursAgo * 3600)), now: now)
    }

    @Test func lowBatteryAsksForACharge() {
        #expect(nudge(20) == .charge(level: 20))
        #expect(nudge(21) == nil)
    }

    @Test func aChargingRingIsLeftAlone() {
        #expect(nudge(10, charging: true) == nil)
    }

    @Test func anOldReadingMayBeFromBeforeACharge() {
        #expect(nudge(10, hoursAgo: 7) == nil)
        #expect(Nudge.lowBattery(Battery(level: 10, isCharging: false), now: now) == nil)
    }

    @Test func remindsOnceADay() {
        #expect(NudgeNotifier.quietPeriod(.charge) == 24 * 3600)
        #expect(NudgeNotifier.quietPeriod(.move) == 3600)
    }
}

@Suite struct RestModeTests {
    let now = RingHistory.timestamp("2026-12-22T18:00:00+00:00")!

    @Test func openPeriodIsResting() {
        #expect(OuraAPI.isResting([["start_day": "2026-12-20", "end_day": NSNull(), "end_time": NSNull()]], now: now))
        #expect(OuraAPI.isResting([["start_day": "2026-12-20"]], now: now))
    }

    @Test func endedPeriodIsNot() {
        #expect(!OuraAPI.isResting([["start_day": "2026-12-20", "end_day": "2026-12-21"]], now: now))
        #expect(!OuraAPI.isResting([["start_day": "2026-12-20", "end_day": "2026-12-22", "end_time": "2026-12-22T09:00:00+00:00"]], now: now))
        #expect(!OuraAPI.isResting([], now: now))
    }

    @Test func onlyTheLatestPeriodCounts() {
        #expect(!OuraAPI.isResting([["start_day": "2026-11-01"], ["start_day": "2026-12-01", "end_day": "2026-12-03"]], now: now))
        let sameDay: [RingHistory.Document] = [
            ["start_day": "2026-12-22", "start_time": "2026-12-22T12:00:00+00:00"],
            ["start_day": "2026-12-22", "start_time": "2026-12-22T08:00:00+00:00", "end_day": "2026-12-22", "end_time": "2026-12-22T09:00:00+00:00"],
        ]
        #expect(OuraAPI.isResting(sameDay, now: now))
    }

    @Test func noMoveNudgeWhileResting() {
        let start = Date.now.addingTimeInterval(-3600)
        var snapshot = Snapshot(days: [DayScores(day: start)], activityClasses: String(repeating: "2", count: 12), activityStart: start)
        #expect(Nudge.stillness(classes: snapshot.activityClasses, start: snapshot.activityStart) != nil)
        snapshot.isResting = true
        #expect(Nudge.current(for: snapshot).isEmpty)
    }
}

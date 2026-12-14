import Foundation
import Testing

@testable import OpenDente

@Suite("App energy history")
struct AppEnergyHistoryTests {
    // 01:00 UTC on 2027-01-15, so every test minute stays inside a single UTC day partition.
    private let base = Date(timeIntervalSince1970: 1_799_971_200 + 3_600)

    private func minute(_ offset: Int, _ apps: [(String, Double)]) -> AppEnergyMinute {
        .init(
            timestamp: base.addingTimeInterval(Double(offset) * 60),
            apps: apps.map { .init(name: $0.0, watts: $0.1) })
    }

    @Test func accumulatorAveragesWattsOverTheSecondsActuallyMeasured() {
        var accumulator = AppEnergyMinuteAccumulator()
        #expect(
            accumulator.add(joules: ["rustc": 50], interval: 5, at: base.addingTimeInterval(5))
                == nil)
        #expect(
            accumulator.add(
                joules: ["rustc": 150, "Mail": 1], interval: 5, at: base.addingTimeInterval(10))
                == nil)
        // 200 J over 10 s = 20 W; Mail's 0.1 W average is exactly at the floor and kept.
        let finished = accumulator.add(joules: [:], interval: 5, at: base.addingTimeInterval(65))
        #expect(finished?.apps == minute(0, [("rustc", 20), ("Mail", 0.1)]).apps)
        #expect(finished?.systemWatts == nil)
    }

    @Test func accumulatorKeepsOnlyTheTopFiveAndDropsQuietApps() {
        var accumulator = AppEnergyMinuteAccumulator()
        let joules = Dictionary(uniqueKeysWithValues: (1...7).map { ("app\($0)", Double($0) * 10) })
        _ = accumulator.add(
            joules: joules.merging(["quiet": 0.1]) { $1 }, interval: 10,
            at: base.addingTimeInterval(10))
        let flushed = accumulator.flush()
        #expect(flushed?.apps.map(\.name) == ["app7", "app6", "app5", "app4", "app3"])
        #expect(accumulator.flush() == nil)
    }

    @Test func summaryBucketsAveragePowerAndMergesTheTail() {
        let minutes = (0..<10).map { minute($0, [("big", 10), ("mid", 4), ("small", 1)]) }
        let summary = AppEnergyHistory.summarize(
            minutes, since: base, until: base.addingTimeInterval(600),
            buckets: 2, seriesLimit: 2)
        #expect(summary.bucketSeconds == 300)
        let first = summary.apps(at: base.addingTimeInterval(90))
        #expect(first.map(\.app) == ["big", "mid", AppEnergySummary.otherApps])
        #expect(first.map(\.watts) == [10, 4, 1])
        #expect(summary.totals.map(\.app) == ["big", "mid", "small"])
        #expect(abs(summary.totals[0].wattHours - 10.0 * 600 / 3600) < 1e-9)
    }

    @Test func restOfMacIsSystemPowerMinusEveryReadableAppAndStaysOutOfTheTopLimit() {
        var accumulator = AppEnergyMinuteAccumulator()
        // 10 s: rustc 30 W and a 2 W tail app, system 40 W: 8 W belongs to nothing readable.
        _ = accumulator.add(
            joules: ["rustc": 300, "tail": 20], interval: 10, at: base.addingTimeInterval(10),
            systemWatts: 40)
        let record = accumulator.flush()
        #expect(record?.appsWatts == 32)
        #expect(record?.systemWatts == 40)
        #expect(record?.restWatts == 8)

        let summary = AppEnergyHistory.summarize(
            [record!], since: base, until: base.addingTimeInterval(600),
            buckets: 2, seriesLimit: 1)
        // The rest never competes for one of the `seriesLimit` app slots.
        #expect(
            summary.series == ["rustc", AppEnergySummary.otherApps, AppEnergySummary.restOfMac])
        #expect(
            summary.apps(at: base).map(\.app) == [
                "rustc", AppEnergySummary.restOfMac, AppEnergySummary.otherApps,
            ])
        #expect(
            abs(
                summary.totals.first { $0.app == AppEnergySummary.restOfMac }!.wattHours - 8.0 * 60
                    / 3600) < 1e-9)
    }

    @Test func recordsWithoutSystemPowerContributeNoRest() {
        let old = minute(0, [("big", 10)])
        #expect(old.restWatts == nil)
        #expect(
            !AppEnergyHistory.summarize([old], since: base, until: base.addingTimeInterval(600))
                .series
                .contains(AppEnergySummary.restOfMac))
    }

    @Test func quietMinutesCountAsRecordedEvenWithoutPoints() {
        let summary = AppEnergyHistory.summarize(
            [minute(0, []), minute(1, [])], since: base,
            until: base.addingTimeInterval(600))
        #expect(summary.points.isEmpty)
        #expect(summary.recordedMinutes == 2)
    }

    @Test func stackedFillsQuietBucketsWithZeroSoStepsDoNotBridgeGaps() {
        let minutes = [minute(0, [("big", 10)]), minute(9, [("mid", 4)])]
        let summary = AppEnergyHistory.summarize(
            minutes, since: base, until: base.addingTimeInterval(600), buckets: 2)
        let stacked = summary.stacked()
        #expect(summary.series == ["big", "mid"])
        // 2 buckets + the closing one, for each of the 2 series.
        #expect(stacked.count == 6)
        #expect(stacked.filter { $0.app == "big" }.map(\.watts) == [2, 0, 0])
        #expect(stacked.filter { $0.app == "mid" }.map(\.watts) == [0, 4.0 / 5, 0])
    }

    @Test func storeRoundTripsRespectsRangeAndClears() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LocalActivityStore(
            directory: directory, retention: .init(minuteDays: 30, eventDays: 30, healthDays: 30))
        let now = base.addingTimeInterval(7200)
        try await store.append(minute(0, [("rustc", 20)]), now: now)
        try await store.append(minute(90, [("Mail", 2)]), now: now)
        let all = try await store.appEnergy(since: base.addingTimeInterval(-60), until: now)
        #expect(all.minutes == [minute(0, [("rustc", 20)]), minute(90, [("Mail", 2)])])
        let late = try await store.appEnergy(since: base.addingTimeInterval(3600), until: now)
        #expect(late.minutes == [minute(90, [("Mail", 2)])])
        try await store.clearHistory()
        #expect(
            try await store.appEnergy(since: base.addingTimeInterval(-60), until: now).minutes
                .isEmpty)
    }
}

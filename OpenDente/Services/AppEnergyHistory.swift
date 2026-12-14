import Foundation

/// The apps that drew the most power during one clock minute, as average watts.
struct AppEnergyMinute: Codable, Equatable, Sendable {
    let timestamp: Date
    let apps: [AppEnergyUsage]
    /// Whole-Mac draw and the sum over every readable app, both averaged over the minute. Absent in records
    /// written before they were stored, which then contribute no "Rest of Mac".
    var systemWatts: Double?
    var appsWatts: Double?
    /// Unplugged for most of the minute. Only those minutes drain the battery, so savings use only them.
    var onBattery: Bool?

    /// Power no readable app accounts for: display, radios, storage and the root/system services macOS hides.
    var restWatts: Double? {
        guard let systemWatts, let appsWatts else { return nil }
        return max(0, systemWatts - appsWatts)
    }
}

/// Folds short energy readings into per-minute records. A reading belongs to the minute it ended in.
struct AppEnergyMinuteAccumulator {
    static let appsPerMinute = 5
    private var minute: Date?
    private var joules: [String: Double] = [:]
    private var seconds: TimeInterval = 0
    private var systemWattSeconds: Double = 0
    private var systemSeconds: TimeInterval = 0
    private var batterySeconds: TimeInterval = 0
    private var powerSourceSeconds: TimeInterval = 0

    /// Returns the previous minute's record when `date` starts a new minute.
    mutating func add(
        joules deltas: [String: Double], interval: TimeInterval, at date: Date,
        systemWatts: Double? = nil, onBattery: Bool? = nil
    ) -> AppEnergyMinute? {
        let start = Date(timeIntervalSince1970: floor(date.timeIntervalSince1970 / 60) * 60)
        let finished = minute.map { $0 != start } == true ? flush() : nil
        minute = start
        seconds += interval
        for (app, value) in deltas { joules[app, default: 0] += value }
        if let systemWatts, systemWatts > 0 {
            systemWattSeconds += systemWatts * interval
            systemSeconds += interval
        }
        if let onBattery {
            powerSourceSeconds += interval
            if onBattery { batterySeconds += interval }
        }
        return finished
    }

    mutating func flush() -> AppEnergyMinute? {
        defer {
            minute = nil
            joules = [:]
            seconds = 0
            systemWattSeconds = 0
            systemSeconds = 0
            batterySeconds = 0
            powerSourceSeconds = 0
        }
        guard let minute, seconds > 0 else { return nil }
        return AppEnergyMinute(
            timestamp: minute,
            apps: AppEnergy.ranked(
                joules: joules, interval: seconds, limit: Self.appsPerMinute),
            systemWatts: systemSeconds > 0 ? systemWattSeconds / systemSeconds : nil,
            appsWatts: joules.values.reduce(0, +) / seconds,
            onBattery: powerSourceSeconds > 0 ? batterySeconds * 2 > powerSourceSeconds : nil)
    }
}

/// Chart-ready view of a range: average watts per app in fixed-size buckets, plus energy totals.
struct AppEnergySummary: Equatable, Sendable {
    struct Point: Identifiable, Equatable, Sendable {
        let start: Date
        let app: String
        let watts: Double
        var id: String { "\(start.timeIntervalSince1970)|\(app)" }
    }
    struct Total: Identifiable, Equatable, Sendable {
        let app: String
        let wattHours: Double
        var id: String { app }
    }

    static let otherApps = "Other Apps"
    static let restOfMac = "Rest of Mac"
    var points: [Point] = []
    var totals: [Total] = []
    /// Series in stacking order: biggest consumer first, merged tail last.
    var series: [String] = []
    /// Minutes with a record, even an empty one, so "nothing recorded" can be told from "nothing above the floor".
    var recordedMinutes = 0
    var bucketSeconds: TimeInterval = 60
    var bucketCount = 0
    var since = Date.distantPast

    /// Every bucket of the range for every series, absent ones at 0 W, plus one closing bucket so the last
    /// step has a width. A stacked step chart would otherwise stretch an app's value across quiet gaps.
    func stacked() -> [Point] {
        var lookup: [String: Double] = [:]
        for point in points { lookup[point.id] = point.watts }
        return (0...bucketCount).flatMap { index -> [Point] in
            let start = since.addingTimeInterval(Double(index) * bucketSeconds)
            return series.map { app in
                let id = Point(start: start, app: app, watts: 0).id
                return Point(start: start, app: app, watts: lookup[id] ?? 0)
            }
        }
    }

    /// Apps in the bucket containing `date`, biggest first.
    func apps(at date: Date) -> [Point] {
        let index = floor(date.timeIntervalSince(since) / bucketSeconds)
        let start = since.addingTimeInterval(index * bucketSeconds)
        return points.filter { $0.start == start }.sorted { $0.watts > $1.watts }
    }
}

enum AppEnergyHistory {
    /// At most `buckets` bars: longer ranges average over longer buckets. Only the `seriesLimit` apps with the
    /// most energy keep their own series; the rest are merged so the legend stays readable.
    static func summarize(
        _ minutes: [AppEnergyMinute], since: Date, until: Date, buckets: Int = 240,
        seriesLimit: Int = 6
    ) -> AppEnergySummary {
        let bucketSeconds = max(
            60, ceil(until.timeIntervalSince(since) / Double(buckets) / 60) * 60)
        var totals: [String: Double] = [:]
        var restJoules = 0.0
        for minute in minutes {
            for app in minute.apps { totals[app.name, default: 0] += app.watts * 60 }
            restJoules += (minute.restWatts ?? 0) * 60
        }
        let series = Set(
            totals.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
                .prefix(seriesLimit).map(\.key))
        var perBucket: [Int: [String: Double]] = [:]
        for minute in minutes where minute.timestamp >= since && minute.timestamp <= until {
            let index = Int(floor(minute.timestamp.timeIntervalSince(since) / bucketSeconds))
            for app in minute.apps {
                perBucket[index, default: [:]][
                    series.contains(app.name) ? app.name : AppEnergySummary.otherApps,
                    default: 0] += app.watts * 60
            }
            if let rest = minute.restWatts, rest > 0 {
                perBucket[index, default: [:]][AppEnergySummary.restOfMac, default: 0] += rest * 60
            }
        }
        let points = perBucket.sorted { $0.key < $1.key }.flatMap { index, apps in
            apps.sorted { $0.key < $1.key }.map {
                AppEnergySummary.Point(
                    start: since.addingTimeInterval(Double(index) * bucketSeconds),
                    app: $0.key, watts: $0.value / bucketSeconds)
            }
        }
        let ordered = totals.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
        let hasOthers = points.contains { $0.app == AppEnergySummary.otherApps }
        let hasRest = restJoules > 0
        let allTotals =
            (ordered.map { ($0.key, $0.value) }
            + (hasRest ? [(AppEnergySummary.restOfMac, restJoules)] : []))
            .sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0 < $1.0 }
        return AppEnergySummary(
            points: points,
            totals: allTotals.map { .init(app: $0.0, wattHours: $0.1 / 3600) },
            series: ordered.map(\.key).filter(series.contains)
                + (hasOthers ? [AppEnergySummary.otherApps] : [])
                + (hasRest ? [AppEnergySummary.restOfMac] : []),
            recordedMinutes: minutes.count,
            bucketSeconds: bucketSeconds,
            bucketCount: Int(ceil(until.timeIntervalSince(since) / bucketSeconds)),
            since: since)
    }
}

/// What the recorder reads from the rest of the app at each sampling tick.
struct AppEnergyContext: Sendable {
    var systemWatts: Double?
    var onBattery: Bool?
}

/// Records per-minute app energy for as long as it runs. A gap far longer than the sampling period
/// means the Mac slept, so that interval is dropped rather than billed to whichever app woke first.
@MainActor
final class AppEnergyRecorder {
    static let period: Duration = .seconds(5)
    private static let maximumGap: TimeInterval = 15
    private var task: Task<Void, Never>?
    private var draining: Task<Void, Never>?

    func start(
        store: LocalActivityStore, context: @escaping @MainActor () -> AppEnergyContext,
        onMinute: @escaping @MainActor (AppEnergyMinute) -> Void,
        report: @escaping @MainActor (Error?) -> Void
    ) {
        guard task == nil else { return }
        task = Task {
            var accumulator = AppEnergyMinuteAccumulator()
            var previous = await Task.detached { AppEnergy.readAll() }.value
            var previousTime = Date()
            func persist(_ minute: AppEnergyMinute?) async {
                guard let minute else { return }
                do {
                    try await store.append(minute)
                    await onMinute(minute)
                    await report(nil)
                } catch { await report(error) }
            }
            while !Task.isCancelled {
                do { try await Task.sleep(for: Self.period) } catch { break }
                let current = await Task.detached { AppEnergy.readAll() }.value
                let now = Date()
                let interval = now.timeIntervalSince(previousTime)
                let sample = await context()
                if interval <= 0 || interval > Self.maximumGap {
                    await persist(accumulator.flush())
                } else {
                    await persist(
                        accumulator.add(
                            joules: AppEnergy.joules(previous: previous, current: current),
                            interval: interval, at: now, systemWatts: sample.systemWatts,
                            onBattery: sample.onBattery))
                }
                previous = current
                previousTime = now
            }
            await persist(accumulator.flush())
        }
    }

    func stop() {
        draining = task
        task = nil
        draining?.cancel()
    }

    /// Waits for the final partial minute to be written.
    func drain() async {
        await draining?.value
        draining = nil
    }
}

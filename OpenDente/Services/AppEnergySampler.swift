import Darwin
import Foundation

struct AppEnergyUsage: Identifiable, Equatable, Sendable, Codable {
    let name: String
    let watts: Double
    var id: String { name }
}

/// Per-app power from the kernel's per-process energy counters (`ri_energy_nj`, what Activity Monitor
/// uses). Readable without root for the user's own processes; system/root processes are skipped.
enum AppEnergy {
    struct Sample: Equatable, Sendable {
        let nanojoules: UInt64
        let app: String
    }

    /// Joules per app between two samples. Processes present in only one sample (started or exited
    /// between readings) are ignored, as are counters that went backwards (pid reuse).
    static func joules(previous: [pid_t: Sample], current: [pid_t: Sample]) -> [String: Double] {
        var joules: [String: Double] = [:]
        for (pid, now) in current {
            guard let before = previous[pid], now.nanojoules >= before.nanojoules else { continue }
            joules[now.app, default: 0] += Double(now.nanojoules - before.nanojoules) / 1e9
        }
        return joules
    }

    static func ranked(
        joules: [String: Double], interval: TimeInterval, limit: Int,
        minimumWatts: Double = 0.1
    ) -> [AppEnergyUsage] {
        guard interval > 0 else { return [] }
        return joules.map { AppEnergyUsage(name: $0.key, watts: $0.value / interval) }
            .filter { $0.watts >= minimumWatts }
            .sorted { $0.watts != $1.watts ? $0.watts > $1.watts : $0.name < $1.name }
            .prefix(limit).map { $0 }
    }

    static func top(
        previous: [pid_t: Sample], current: [pid_t: Sample], interval: TimeInterval,
        limit: Int, minimumWatts: Double = 0.1
    ) -> [AppEnergyUsage] {
        ranked(
            joules: joules(previous: previous, current: current), interval: interval, limit: limit,
            minimumWatts: minimumWatts)
    }

    /// Helpers live inside their app's bundle (`Chrome.app/…/Chrome Helper.app/…`), so the outermost
    /// `.app` names the whole group. Processes outside any bundle (rustc, node) use the executable name.
    static func appName(path: String) -> String {
        let parts = path.split(separator: "/")
        if let bundle = parts.first(where: { $0.hasSuffix(".app") }) {
            return String(bundle.dropLast(4))
        }
        return parts.last.map(String.init) ?? path
    }

    static func readAll() -> [pid_t: Sample] {
        let capacity = Int(proc_listallpids(nil, 0))
        guard capacity > 0 else { return [:] }
        var pids = [pid_t](repeating: 0, count: capacity * 2)
        let count = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size)))
        guard count > 0 else { return [:] }
        var samples: [pid_t: Sample] = [:]
        var path = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        for pid in pids.prefix(count) where pid > 0 {
            var usage = rusage_info_v6()
            let status = withUnsafeMutablePointer(to: &usage) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                    proc_pid_rusage(pid, RUSAGE_INFO_V6, $0)
                }
            }
            guard status == 0, proc_pidpath(pid, &path, UInt32(path.count)) > 0 else { continue }
            samples[pid] = Sample(
                nanojoules: usage.ri_energy_nj, app: appName(path: String(cString: path)))
        }
        return samples
    }
}

/// Samples only while `run()` is executing, so a closed popover costs nothing.
@MainActor
final class AppEnergySampler: ObservableObject {
    static let interval: Duration = .seconds(2)
    @Published private(set) var top: [AppEnergyUsage] = []
    @Published private(set) var isMeasuring = true

    func run() async {
        top = []
        isMeasuring = true
        var previous = await Task.detached { AppEnergy.readAll() }.value
        var previousTime = ContinuousClock.now
        while !Task.isCancelled {
            do { try await Task.sleep(for: Self.interval) } catch { return }
            let current = await Task.detached { AppEnergy.readAll() }.value
            let now = ContinuousClock.now
            let elapsed = previousTime.duration(to: now)
            let seconds =
                Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
            top = AppEnergy.top(previous: previous, current: current, interval: seconds, limit: 3)
            isMeasuring = false
            previous = current
            previousTime = now
        }
    }
}

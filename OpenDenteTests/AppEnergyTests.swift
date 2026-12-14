import Foundation
import Testing

@testable import OpenDente

@Suite("Per-app energy")
struct AppEnergyTests {
    private func sample(_ joules: Double, _ app: String) -> AppEnergy.Sample {
        .init(nanojoules: UInt64(joules * 1e9), app: app)
    }

    @Test func helperProcessesAreSummedIntoTheirApp() {
        let before: [pid_t: AppEnergy.Sample] = [
            1: sample(0, "Chrome"), 2: sample(0, "Chrome"), 3: sample(0, "Mail"),
        ]
        let after: [pid_t: AppEnergy.Sample] = [
            1: sample(10, "Chrome"), 2: sample(20, "Chrome"), 3: sample(10, "Mail"),
        ]
        let top = AppEnergy.top(previous: before, current: after, interval: 2, limit: 5)
        #expect(top == [.init(name: "Chrome", watts: 15), .init(name: "Mail", watts: 5)])
    }

    @Test func newProcessesAndResetCountersAreIgnoredAndQuietAppsDropped() {
        let before: [pid_t: AppEnergy.Sample] = [1: sample(100, "Reused"), 2: sample(0, "Idle")]
        let after: [pid_t: AppEnergy.Sample] = [
            1: sample(5, "Reused"), 2: sample(0.05, "Idle"), 9: sample(50, "Born"),
        ]
        #expect(AppEnergy.top(previous: before, current: after, interval: 1, limit: 5).isEmpty)
    }

    @Test func limitKeepsTheHungriest() {
        let before: [pid_t: AppEnergy.Sample] = [
            1: sample(0, "A"), 2: sample(0, "B"), 3: sample(0, "C"),
        ]
        let after: [pid_t: AppEnergy.Sample] = [
            1: sample(1, "A"), 2: sample(3, "B"), 3: sample(2, "C"),
        ]
        #expect(
            AppEnergy.top(previous: before, current: after, interval: 1, limit: 2).map(\.name) == [
                "B", "C",
            ])
    }

    @Test func appNameUsesOutermostBundleOrExecutable() {
        #expect(
            AppEnergy.appName(
                path:
                    "/Applications/Google Chrome.app/Contents/Frameworks/X.framework/Helpers/Google Chrome Helper.app/Contents/MacOS/Google Chrome Helper"
            ) == "Google Chrome")
        #expect(AppEnergy.appName(path: "/Users/me/.cargo/bin/rustc") == "rustc")
    }

    @Test func readsLiveCountersIncludingThisProcess() {
        let samples = AppEnergy.readAll()
        #expect(samples[getpid()] != nil)
    }
}

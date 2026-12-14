import XCTest

@testable import OpenDente

@MainActor
final class HeavyAppNotificationTests: XCTestCase {
    private let suiteName = "com.opendente.tests.heavyapp"
    private var settings: AppSettings!
    private var sender: RecordingNotificationSender!
    private var service: NotificationService!

    override func setUp() async throws {
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        settings = AppSettings(defaults: defaults)
        sender = RecordingNotificationSender()
        service = NotificationService(sender: sender)
    }

    override func tearDown() async throws {
        UserDefaults.standard.removePersistentDomain(forName: suiteName)
    }

    func testEveryAlertIsDeliveredWithoutTheSameEventDeduplication() {
        let alert = HeavyAppMonitor.Alert(name: "rustc", watts: 31.6, minutes: 5)
        service.sendHeavyApp(alert, settings: settings)
        service.sendHeavyApp(.init(name: "Xcode", watts: 20, minutes: 5), settings: settings)
        XCTAssertEqual(
            sender.requests.map(\.identifier),
            ["com.opendente.heavyApp.rustc", "com.opendente.heavyApp.Xcode"])
        XCTAssertTrue(sender.requests[0].content.body.contains("rustc"))
        XCTAssertTrue(sender.requests[0].content.body.contains("32"))
    }

    func testRespectsTheGlobalAndThePerKindSwitch() {
        let alert = HeavyAppMonitor.Alert(name: "rustc", watts: 30, minutes: 5)
        settings.notifyHeavyApp = false
        service.sendHeavyApp(alert, settings: settings)
        settings.notifyHeavyApp = true
        settings.showNotifications = false
        service.sendHeavyApp(alert, settings: settings)
        XCTAssertTrue(sender.requests.isEmpty)
    }

    func testThresholdIsClampedAndDefaultsToFifteenWatts() {
        XCTAssertEqual(settings.heavyAppWatts, 15)
        settings.heavyAppWatts = 500
        XCTAssertEqual(settings.heavyAppWatts, 60)
        settings.heavyAppWatts = 1
        XCTAssertEqual(settings.heavyAppWatts, 5)
    }
}

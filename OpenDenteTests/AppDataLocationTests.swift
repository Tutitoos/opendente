import Foundation
import Testing

@testable import OpenDente

@Suite("App data location")
struct AppDataLocationTests {
    @Test func environmentOverrideReplacesApplicationSupport() {
        let root = AppDataLocation.root(environment: [
            AppDataLocation.environmentKey: "/tmp/od-test"
        ])
        #expect(root.path == "/tmp/od-test")
    }

    @Test func tildeIsExpandedInTheOverride() {
        let root = AppDataLocation.root(environment: [AppDataLocation.environmentKey: "~/od-test"])
        #expect(root.path == NSHomeDirectory() + "/od-test")
    }

    @Test func emptyOrMissingOverrideUsesApplicationSupport() {
        let expected = AppDataLocation.root(environment: [:])
        #expect(expected.path.hasSuffix("/Library/Application Support/OpenDente"))
        #expect(AppDataLocation.root(environment: [AppDataLocation.environmentKey: ""]) == expected)
    }
}

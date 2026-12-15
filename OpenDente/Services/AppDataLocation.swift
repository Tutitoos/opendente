import Foundation

/// Where OpenDente keeps its files. `OPENDENTE_DATA_DIR` redirects everything, so a test or preview
/// instance never writes into the real history under Application Support.
enum AppDataLocation {
    static let environmentKey = "OPENDENTE_DATA_DIR"

    static func root(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        files: FileManager = .default
    ) -> URL {
        if let override = environment[environmentKey], !override.isEmpty {
            return URL(
                fileURLWithPath: (override as NSString).expandingTildeInPath, isDirectory: true)
        }
        let support =
            files.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? files.homeDirectoryForCurrentUser.appendingPathComponent(
                "Library/Application Support")
        return support.appendingPathComponent("OpenDente", isDirectory: true)
    }
}

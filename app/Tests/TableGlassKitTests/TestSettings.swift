import Foundation

/// The name for a test's own `UserDefaults`: a file in the temporary folder. With a plain name each run would leave
/// files in ~/Library/Preferences, because macOS keeps an empty one also after `removePersistentDomain`.
func testSuite(_ name: String) -> String { testSettingsFolder.appendingPathComponent(name).path }

private let testSettingsFolder: URL = {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("tableglass-test-settings", isDirectory: true)
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
}()

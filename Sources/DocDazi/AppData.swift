import Foundation

/// Where DocDazi keeps files of its own: version history and recovered notes.
enum AppData {
    static let folder: URL = {
        #if DEBUG
        // Tests save hundreds of files. What they leave goes to a folder that is removed when they end.
        if NSClassFromString("XCTestCase") != nil {
            atexit { try? FileManager.default.removeItem(at: AppData.testFolder) }
            return testFolder
        }
        #endif
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("DocDazi", isDirectory: true)
    }()

    #if DEBUG
    private static let testFolder = FileManager.default.temporaryDirectory
        .appendingPathComponent("DocDazi-tests-\(UUID().uuidString)", isDirectory: true)
    #endif
}

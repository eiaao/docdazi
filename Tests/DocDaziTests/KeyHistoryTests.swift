import XCTest
@testable import DocDazi

/// Version History keeps nothing of files that usually hold passwords or keys.
final class KeyHistoryTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("KeyHistory-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: folder) }

    private func file(_ name: String, _ text: String = "old") throws -> URL {
        let url = folder.appendingPathComponent(name)
        try text.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    /// Versions as releases before this rule left them.
    @discardableResult
    private func plantVersions(of file: URL, _ texts: [String], note: Bool = true) throws -> URL {
        let versions = History.folder(for: file)
        try FileManager.default.createDirectory(at: versions, withIntermediateDirectories: true)
        for (index, text) in texts.enumerated() {
            try text.write(to: versions.appendingPathComponent("2026-01-0\(index + 1)T00-00-00Z.snapshot"), atomically: true, encoding: .utf8)
        }
        if note { try file.path.write(to: versions.appendingPathComponent("path.txt"), atomically: true, encoding: .utf8) }
        return versions
    }

    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    /// Files anywhere in the app's data that contain `text`.
    private func stored(_ text: String) throws -> [String] {
        let all = try XCTUnwrap(FileManager.default.enumerator(at: AppData.folder, includingPropertiesForKeys: [.isRegularFileKey]))
        return try all.compactMap { $0 as? URL }.filter {
            try $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true && Data(contentsOf: $0).range(of: Data(text.utf8)) != nil
        }.map(\.path)
    }

    func testNames() {
        for name in [".env", ".env.local", ".ENV", "id_rsa", "id_rsa.pub", "ID_DSA", "id_ecdsa", "id_ed25519_work", "server.pem", "a.KEY", "a.ppk",
                     "a.p12", "a.pfx", "a.jks", "a.keystore", ".npmrc", ".pypirc", ".netrc", "_netrc", ".pgpass", ".htpasswd",
                     "aws-credentials.json", "My Secrets.md"] {
            XCTAssertTrue(History.isKeyFile(folder.appendingPathComponent(name)), name)
        }
        for name in ["notes.md", "env.md", "my.env", "my_id_rsa", "keys.md", "a.pem.txt", "npmrc", ".npmrc.md", "a.keynote"] {
            XCTAssertFalse(History.isKeyFile(folder.appendingPathComponent(name)), name)
        }
        XCTAssertFalse(History.isKeyFile(URL(fileURLWithPath: "/tmp/secret/.env/notes.md")), "only the file's own name counts")
    }

    @MainActor
    func testSavingAKeyFileLeavesNoCopyInTheAppsData() throws {
        let first = "TOKEN=\(UUID().uuidString)", second = "TOKEN=\(UUID().uuidString)", planted = "TOKEN=\(UUID().uuidString)"
        let env = try file(".env", first)
        let store = ReaderStore()
        store.open(env)
        // Between open and save, as a release without the rule running beside this one would.
        try plantVersions(of: env, [planted])
        store.editorDidChange(second)
        XCTAssertTrue(store.save())
        store.editorDidChange("TOKEN=")
        XCTAssertTrue(store.save())
        XCTAssertEqual(try String(contentsOf: env, encoding: .utf8), "TOKEN=")
        for text in [first, second, planted] { XCTAssertEqual(try stored(text), []) }
        History.add(second, to: env) // what restoring a version does
        XCTAssertEqual(try stored(second), [])
    }

    @MainActor
    func testOpeningAKeyFileRemovesItsVersions() throws {
        let env = try file(".env")
        let versions = try plantVersions(of: env, ["a", "b"], note: false)
        ReaderStore().open(env, quiet: true, remember: false)
        XCTAssertFalse(exists(versions))
    }

    func testCleanupRemovesKeyVersionsAndNothingElse() throws {
        let noted = try plantVersions(of: folder.appendingPathComponent("gone/.env"), ["a", "b"])
        let remembered = folder.appendingPathComponent("server.pem")
        let rememberedVersions = try plantVersions(of: remembered, ["a"], note: false)
        let unknown = try plantVersions(of: folder.appendingPathComponent("id_rsa"), ["a"], note: false)
        let notes = folder.appendingPathComponent("notes.md")
        try plantVersions(of: notes, ["one", "two", "three"])

        let leftovers = History.removeAllKeyVersions(remembered: [remembered, notes])

        XCTAssertTrue(leftovers.isEmpty, "\(leftovers)")
        XCTAssertFalse(exists(noted))
        XCTAssertFalse(exists(rememberedVersions))
        XCTAssertTrue(exists(unknown), "nothing says whose these are")
        XCTAssertEqual(try Set(History.versions(of: notes).map { try String(contentsOf: $0.url, encoding: .utf8) }), ["one", "two", "three"])
    }

    /// A version that cannot be deleted is reported, the others go, and the next try still finds it.
    @MainActor
    func testVersionsThatCannotBeDeletedAreReported() throws {
        let env = try file(".env")
        let versions = try plantVersions(of: env, ["a", "b", "c"])
        let locked = versions.appendingPathComponent("2026-01-02T00-00-00Z.snapshot")
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: locked.path) }

        XCTAssertEqual(History.removeAllKeyVersions(remembered: []).map(\.file?.path), [env.path])
        XCTAssertEqual(try Set(FileManager.default.contentsOfDirectory(atPath: versions.path)), [locked.lastPathComponent, "path.txt"])

        let show = History.showLeftovers
        defer { History.showLeftovers = show }
        var shown: [String?] = []
        History.showLeftovers = { shown += $0.map(\.file?.path) }
        let store = ReaderStore()
        store.open(env, quiet: true)
        store.editorDidChange("new")
        XCTAssertTrue(store.save())
        XCTAssertEqual(shown, [env.path], "once per run, not at every save")

        try FileManager.default.setAttributes([.immutable: false], ofItemAtPath: locked.path)
        XCTAssertTrue(History.removeAllKeyVersions(remembered: []).isEmpty)
        XCTAssertFalse(exists(versions))
    }

    @MainActor
    func testOrdinaryFilesKeepTheirVersions() throws {
        let notes = try file("notes.md", "first")
        try plantVersions(of: notes, ["one", "two"])
        for version in History.versions(of: notes) {
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -3600)], ofItemAtPath: version.url.path)
        }
        let store = ReaderStore()
        store.open(notes)
        store.editorDidChange("second")
        XCTAssertTrue(store.save())
        XCTAssertEqual(try Set(History.versions(of: notes).map { try String(contentsOf: $0.url, encoding: .utf8) }), ["one", "two", "first"])
    }

    @MainActor
    func testVersionHistorySaysWhyThereIsNothing() {
        let env = folder.appendingPathComponent(".env"), notes = folder.appendingPathComponent("notes.md")
        var texts = Set<String>()
        for language in ["en", "es", "zh-Hans"] {
            let t = { ReaderLanguage.text($0, language: language) }
            let key = HistoryView.emptyText(for: env, leftover: nil, t: t)
            XCTAssertNotEqual(key, HistoryView.emptyText(for: notes, leftover: nil, t: t))
            texts.insert(key)
            let leftover = History.Leftover(folder: folder, file: env, error: CocoaError(.fileWriteNoPermission))
            XCTAssertTrue(HistoryView.emptyText(for: env, leftover: leftover, t: t).contains(folder.path))
        }
        XCTAssertEqual(texts.count, 3, "translated in every language")
    }
}

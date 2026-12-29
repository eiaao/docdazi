import Foundation

/// The program that keeps what was seen last of the files in the working folders and compares with it, and the remarks
/// for an AI (Notes.swift). It is the code of the Windows app (desktop/src-tauri: serve.rs, seen.rs, inbox.rs), started
/// once per app: a line of JSON for each request, one for each answer. It ends with the app, whatever way that ends, because its input does.
final class SeenHelper: @unchecked Sendable {
    /// What went wrong, in a word the app knows and in words for the user.
    struct Failure: LocalizedError, Decodable, Equatable {
        var code: String
        var message: String
        var errorDescription: String? { message }
        /// The file is not the one on the screen any more. Nothing was written.
        static let wentOn = Failure(code: "conflict", message: "")
    }

    /// What is told without having been asked for.
    enum News {
        /// It stopped by itself and was started again; with `again` false it stopped too often to go on.
        case stopped(again: Bool)
        /// What the user saved could not be noted as seen. Told once for each reason, until it works again.
        case unwritten(Error)
        /// Something is new about the remarks or the AIs that take them.
        case notesChanged
        /// An AI wants a file shown in the window of a folder; `opened` answers it.
        case open(name: String, path: String, folder: String)
    }

    /// Tests put one with data of its own here.
    static var shared = SeenHelper(program: bundled, data: AppData.folder, isOn: { AppPreferences.tracksChangesNow })

    static let bundled: URL = {
        #if DEBUG
        // Tests run in no app: they take the one scripts/build-helper.sh leaves.
        if NSClassFromString("XCTestCase") != nil {
            return URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../.build/helper/docdazi").standardizedFileURL
        }
        #endif
        return Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/docdazi")
    }()

    private struct Request {
        let line: Data
        let answered: (Result<Data, Error>) -> Void
        /// A note of a save is asked for again when the helper stopped before it answered: noting it twice does no harm.
        var survives: Bool
    }

    let program: URL
    private let data: URL
    private let isOn: () -> Bool
    /// Runs on the main thread.
    var tell: (News) -> Void = { _ in }

    /// Everything below is touched on this queue only.
    private let queue = DispatchQueue(label: "DocDazi.SeenHelper", qos: .userInitiated)
    private var process: Process?
    private var input: FileHandle?
    private var waiting: [Int: Request] = [:]
    private var number = 0
    private var stops: [Date] = []
    private var ended: DispatchSemaphore?
    /// Why it cannot run: it stopped too often, or the app is closing.
    private var refusal: Failure?

    /// Saves that were not noted yet.
    private let noting = DispatchGroup()
    private let lock = NSLock()
    /// How many files the app has written, and when each was written last.
    private var writes = 0
    private var lastWrite: [String: Int] = [:]
    /// Why the last save could not be noted.
    private var unwritten: String?

    init(program: URL, data: URL, isOn: @escaping () -> Bool = { true }) {
        self.program = program
        self.data = data
        self.isOn = isOn
    }

    // MARK: Requests

    private struct Asked<Fields: Encodable>: Encodable {
        let id: Int
        let command: String
        let fields: Fields
        private enum Key: String, CodingKey { case id, command }
        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: Key.self)
            try container.encode(id, forKey: .id)
            try container.encode(command, forKey: .command)
            try fields.encode(to: encoder)
        }
    }

    private struct Answer<Value: Decodable>: Decodable {
        let result: Result<Value, Failure>
        private enum Key: String, CodingKey { case result, error }
        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: Key.self)
            if let failure = try container.decodeIfPresent(Failure.self, forKey: .error) { result = .failure(failure) }
            else { result = .success(try container.decode(Value.self, forKey: .result)) }
        }
    }

    struct Nothing: Codable {}

    /// Texts are put in JSON and read from it on the caller's thread, which is never the main one.
    nonisolated func ask<Value: Decodable>(_ command: String, _ fields: some Encodable = Nothing(), survives: Bool = false,
                                                   as: Value.Type = Value.self) async throws -> Value {
        let id = queue.sync { number += 1; return number }
        var line = try JSONEncoder().encode(Asked(id: id, command: command, fields: fields))
        line.append(0x0A)
        let answer = try await withCheckedThrowingContinuation { continuation in
            let request = Request(line: line, answered: { continuation.resume(with: $0) }, survives: survives)
            queue.async { self.send(request, id: id) }
        }
        return try JSONDecoder().decode(Answer<Value>.self, from: answer).result.get()
    }

    private func send(_ request: Request, id: Int) {
        do {
            if process == nil { try start() }
        } catch {
            request.answered(.failure(error))
            return
        }
        waiting[id] = request
        // When it has just stopped this fails; its output ends too, and that sees to what waits.
        do { try input?.write(contentsOf: request.line) } catch { NSLog("DocDazi: %@", error.localizedDescription) }
    }

    // MARK: The program

    private func start() throws {
        if let refusal { throw refusal }
        let task = Process()
        task.executableURL = program
        task.arguments = ["serve", data.path] + (isOn() ? [] : ["off"])
        let stdin = Pipe(), stdout = Pipe()
        task.standardInput = stdin
        task.standardOutput = stdout
        let ended = DispatchSemaphore(value: 0)
        task.terminationHandler = { _ in ended.signal() }
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        try task.run()
        // Writing to one that stopped must fail instead of raising SIGPIPE, which would end the app.
        _ = fcntl(stdin.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        process = task
        input = stdin.fileHandleForWriting
        self.ended = ended
        let output = stdout.fileHandleForReading
        Thread.detachNewThread { [weak self] in
            var rest = Data()
            var failure: Failure?
            // Until its output ends: `availableData` is empty then.
            while case let chunk = output.availableData, !chunk.isEmpty {
                // Long lines come in many pieces: only what is new is looked through.
                var from = rest.count
                rest.append(chunk)
                var begin = 0
                while let newline = rest[from...].firstIndex(of: 0x0A) {
                    let line = Data(rest[begin..<newline])
                    begin = newline + 1
                    from = begin
                    if let refused = self?.heard(line) { failure = refused }
                }
                if begin > 0 { rest = Data(rest[begin...]) }
            }
            self?.queue.async { self?.stopped(task, failure) }
        }
    }

    private struct Head: Decodable { let id: Int?, error: Failure?, event: String?, name: String?, path: String?, folder: String? }

    /// An answer goes to whoever waits for it. Returns why the helper does not start, when that is what it says.
    private func heard(_ line: Data) -> Failure? {
        do {
            let head = try JSONDecoder().decode(Head.self, from: line)
            guard let id = head.id else {
                if head.event == "notes-changed" { DispatchQueue.main.async { self.tell(.notesChanged) } }
                if head.event == "open", let name = head.name, let path = head.path, let folder = head.folder {
                    DispatchQueue.main.async { self.tell(.open(name: name, path: path, folder: folder)) }
                }
                return head.error
            }
            queue.async { self.waiting.removeValue(forKey: id)?.answered(.success(line)) }
        } catch {
            NSLog("DocDazi: the helper said something else: %@", String(decoding: line.prefix(200), as: UTF8.self))
        }
        return nil
    }

    private func stopped(_ task: Process, _ failure: Failure?) {
        guard process === task else { return }
        process = nil
        input = nil
        let left = waiting.sorted { $0.key < $1.key }
        waiting = [:]
        if let failure {
            left.forEach { $0.value.answered(.failure(failure)) }
            return
        }
        let closing = refusal != nil
        stops = stops.filter { $0.timeIntervalSinceNow > -60 } + [Date()]
        if !closing, stops.count > 3 { refusal = Failure(code: "stopped", message: "docdazi: \(stops.count)×") }
        let gone = Failure(code: "stopped", message: "docdazi")
        for (id, request) in left {
            guard request.survives, refusal == nil else { request.answered(.failure(gone)); continue }
            send(request, id: id)
        }
        if !closing {
            let again = refusal == nil
            DispatchQueue.main.async { self.tell(.stopped(again: again)) }
        }
    }

    /// The app closes: what was saved is noted first. Waits no longer than `limit` for either.
    func finish(limit: TimeInterval = 3) {
        if noting.wait(timeout: .now() + limit) == .timedOut { NSLog("DocDazi: the last saves were not noted as seen") }
        let ended: DispatchSemaphore? = queue.sync {
            refusal = Failure(code: "closed", message: "docdazi")
            guard process != nil else { return nil }
            do { try input?.close() } catch { NSLog("DocDazi: %@", error.localizedDescription) }
            return self.ended
        }
        if ended?.wait(timeout: .now() + limit) == .timedOut { NSLog("DocDazi: the helper is still writing") }
    }

    #if DEBUG
    /// Its process, for tests that stop it.
    var pid: pid_t? { queue.sync { process?.processIdentifier } }
    #endif

    // MARK: What the app writes itself

    /// A folder is looked at in between: what the app wrote meanwhile may show there before it was noted.
    struct Moment { fileprivate let writes: Int }

    func now() -> Moment { lock.withLock { Moment(writes: writes) } }
    func wrote(_ url: URL, since moment: Moment) -> Bool {
        lock.withLock { lastWrite[url.standardizedFileURL.path].map { $0 > moment.writes } ?? false }
    }

    /// Waits until what was written by now is noted.
    func noted() async {
        await withCheckedContinuation { continuation in noting.notify(queue: queue) { continuation.resume() } }
    }

    private struct Path: Encodable { let path: String }
    private struct Bytes: Encodable { let bytes: Data }
    private struct Saved: Encodable { let path: String, based: String?, bytes: Data }

    /// What names a file with these bytes.
    func hash(_ bytes: Data) -> Task<String, Error> {
        Task.detached { try await self.ask("hash", Bytes(bytes: bytes)) }
    }

    /// A document was written: that counts as seen, unless something its text is `based` on was not. Without `based` all of
    /// it was made in the app. Returns the new name of the file. Call it once the file is there: ending in
    /// between leaves it as a change to look at, never the other way round.
    func saved(_ bytes: Data, at url: URL, based: Task<String, Error>?) -> Task<String, Error> {
        written(url) { path in
            try await self.ask("saved", Saved(path: path, based: based?.value, bytes: bytes), survives: true)
        }
    }

    /// The app has put a file there that no document holds: a picture, a copy, a page that was exported.
    func made(_ url: URL) {
        _ = written(url) { path in try await self.ask("made", Path(path: path), survives: true, as: Nothing?.self) }
    }

    private func written<Value: Sendable>(_ url: URL, _ note: @escaping @Sendable (String) async throws -> Value) -> Task<Value, Error> {
        let path = url.standardizedFileURL.path
        touched(url)
        return beforeClosing {
            do {
                let noted = try await note(path)
                self.lock.withLock { self.unwritten = nil }
                return noted
            } catch {
                let why = error.localizedDescription
                if self.lock.withLock({ defer { self.unwritten = why }; return self.unwritten != why }) { DispatchQueue.main.async { self.tell(.unwritten(error)) } }
                throw error
            }
        }
    }

    /// Something the app does not close before.
    func beforeClosing<Value: Sendable>(_ work: @escaping @Sendable () async throws -> Value) -> Task<Value, Error> {
        noting.enter()
        return Task.detached {
            defer { self.noting.leave() }
            return try await work()
        }
    }

    // MARK: What was seen

    private struct Look: Encodable { let folder: String, names: FileTypes.Names }
    private struct Compare: Encodable { let folder: String, path: String, hash: String, text: String? }
    private struct Mark: Encodable { let files: [Looked] }
    private struct Switch: Encodable { let on: Bool }

    /// What the user looked at: a file, which state of it, and its text for when it went on since.
    struct Looked: Encodable { let path: String, hash: String?, text: String? }

    func unseenFiles(in folder: URL) async throws -> Unlooked {
        try await ask("unseen_files", Look(folder: folder.standardizedFileURL.path, names: FileTypes.known))
    }

    func compare(_ file: URL, in folder: URL, hash: String, text: String?) async throws -> Compared {
        try await ask("compare_seen", Compare(folder: folder.standardizedFileURL.path, path: file.standardizedFileURL.path, hash: hash, text: text))
    }

    /// Returns the step, for `undo`.
    @discardableResult
    func see(_ files: [Looked]) async throws -> Int { try await ask("mark_seen", Mark(files: files)) }

    /// What is kept takes this many bytes.
    func size() async throws -> Int { try await ask("seen_size") }
    func clear() async throws { let _: Nothing? = try await ask("clear_seen") }

    /// Switched on again it goes on from what was seen before, also after it had stopped too often.
    func track(_ on: Bool) async throws {
        queue.sync { if on, refusal?.code == "stopped" { refusal = nil; stops = [] } }
        let _: Nothing? = try await ask("track_changes", Switch(on: on))
    }
}

// MARK: - Taking changes back

extension SeenHelper {
    /// A file with changes, and which state of it is meant: `hash` is of the one on the screen, or in the list; nil when it is gone.
    struct Target: Encodable {
        let folder: String, path: String, hash: String?, encoding: String?
        /// What a whole file was listed as: one that is something else by now is left as it is.
        let state: SeenState?
        init(_ file: URL, in folder: URL, hash: String?, encoding: TextEncoding?, state: SeenState? = nil) {
            self.folder = folder.standardizedFileURL.path
            path = file.standardizedFileURL.path
            self.hash = hash
            self.encoding = encoding?.name
            self.state = state
        }
    }

    /// A file as it was written.
    struct Document: Decodable {
        struct Baseline: Decodable { let hash: String }
        /// With line feeds only, and without a byte order mark.
        let text: String
        let encoding: String
        let baseline: Baseline
    }

    /// What was done. `path`: where the file is now; `compared`: what is left to look at in it.
    struct Restored: Decodable { let step: Int, path: String?, document: Document?, compared: Compared? }
    struct Undone: Decodable { let path: String?, document: Document? }

    private struct Place: Encodable {
        let asked: Target, place: Compared.Change
        private enum Key: String, CodingKey { case place }
        func encode(to encoder: Encoder) throws {
            try asked.encode(to: encoder)
            var container = encoder.container(keyedBy: Key.self)
            try container.encode(place, forKey: .place)
        }
    }
    private struct File: Encodable { let path: String, hash: String }
    private struct Step: Encodable { let step: Int }

    /// Puts a place back, or one of its rows.
    func restore(_ change: LineChange, _ asked: Target) async throws -> Restored {
        try await ask("restore_place", Place(asked: asked, place: Compared.Change(start: change.lines.lowerBound, end: change.lines.upperBound,
                                                                                 oldStart: change.old.lowerBound, oldEnd: change.old.upperBound, rows: nil)))
    }
    /// Puts back the text of a file, the file itself when it is gone, or its name.
    func restore(_ asked: Target) async throws -> Restored { try await ask("restore_file", asked) }
    /// Whether a file is the one with this hash.
    func isStill(_ file: URL, _ hash: String) async throws -> Bool { try await ask("is_still", File(path: file.standardizedFileURL.path, hash: hash)) }
    /// The app has moved this one to the Trash. Returns the step; before that is taken back the app moves the file back.
    func removed(_ file: URL, _ hash: String) async throws -> Int { try await ask("removed", File(path: file.standardizedFileURL.path, hash: hash)) }
    func undo(_ step: Int) async throws -> Undone { try await ask("undo_step", Step(step: step)) }

    /// Waits for what is asked. Taking back is one step in the order of what the user does: until it is done nothing
    /// may be typed, nor the step before it be taken back. Not for what may take long.
    func now<Value>(_ work: @escaping @Sendable (SeenHelper) async throws -> Value) throws -> Value {
        let done = DispatchSemaphore(value: 0)
        var result: Result<Value, Error>?
        Task.detached(priority: .userInitiated) {
            do { result = .success(try await work(self)) } catch { result = .failure(error) }
            done.signal()
        }
        done.wait()
        return try result!.get()
    }

    /// The app has just changed this file: a look at the folder that is under way may still find it as it was.
    func touched(_ file: URL) { lock.withLock { writes += 1; lastWrite[file.standardizedFileURL.path] = writes } }
}

// MARK: - Answers

/// Why only that a file changed can be told, not what it was.
enum Unshown: String, Decodable { case secret, large, full, binary, unread }

enum SeenState: String, Codable { case unknown, same, new, changed, deleted, renamed }

/// A file with something that was not looked at yet.
struct UnseenFile: Decodable, Equatable {
    let path: String
    let state: SeenState
    let from: String?
    let count: Int?
    let why: Unshown?
    let hash: String?
    var url: URL { URL(fileURLWithPath: path, isDirectory: false) }
}

struct Unlooked: Decodable {
    struct Trouble: Decodable, Equatable { let code: String, message: String }
    let files: [UnseenFile]
    /// Another branch was checked out since everything was seen.
    let switched: Bool
    let trouble: Trouble?
}

/// A document against what was seen of it.
struct Compared: Decodable {
    /// `rows`: those of a table it is made of, when each of them can go back alone.
    struct Change: Codable { let start: Int, end: Int, oldStart: Int, oldEnd: Int, rows: [Change]? }
    let state: SeenState
    let from: String?
    let why: Unshown?
    let old: String?
    let changes: [Change]
    let rewritten: Bool
    let moved: Bool
}

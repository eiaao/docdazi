import CoreServices
import Foundation

/// Tells that something in a folder changed, so that the tree and the Git letters follow what other
/// programs do. What changed is not said: the folder is read again.
///
/// Changes that come close together are told once. Inside generated folders (`node_modules`, `dist`)
/// they are told only when the writing is over. Of what Git writes, only what the letters depend on
/// counts; reading the state writes nothing there (GIT_OPTIONAL_LOCKS), so telling never causes another change.
final class FolderWatch {
    struct Change: Equatable {
        /// Files, not only Git's index or branches.
        var files: Bool
        /// Git's index or branches: something was staged, committed or checked out.
        var git: Bool
    }

    private enum Kind { case files, generated, git }

    /// Told this long after the last change of a burst,
    private static let settle: TimeInterval = 0.2
    /// but not later than this after its first.
    private static let longest: TimeInterval = 1
    /// How long generated folders must have been still.
    private static let still: TimeInterval = 2

    private let root: String
    private let tell: (Change) -> Void
    /// On the main thread only.
    private var stopped = false
    /// Everything below is touched on this queue only.
    let queue = DispatchQueue(label: "DocDazi.FolderWatch", qos: .utility)
    /// Where Git keeps its records, when that is not inside `root`.
    private var records: [String] = []
    private var streams: [FSEventStreamRef] = []
    /// Changes that were not told yet: when the first and the last came.
    private var waiting: [Kind: (first: Date, last: Date)] = [:]
    private var timer: DispatchWorkItem?

    /// `tell` runs on the main thread, until `stop`.
    init(_ folder: URL, tell: @escaping (Change) -> Void) {
        // The system reports real paths, such as /private/var for /var.
        root = Self.real(folder.path)
        self.tell = tell
        let asked = Date()
        queue.async { [self] in
            watch(root)
            // On a busy system the watch takes seconds to begin, and what changed by then was not heard.
            if Date().timeIntervalSince(asked) > Self.settle {
                add(.files)
                add(.git)
            }
            // A folder inside a repository, a linked work tree and a submodule have Git's records elsewhere.
            records = GitStatus.records(of: URL(fileURLWithPath: root)).map(Self.real).filter { !Self.contains(root, $0) }
            guard !records.isEmpty else { return }
            records.forEach(watch)
            // They may have changed before they were watched.
            add(.git)
        }
    }

    /// Ends it. Nothing is told afterwards.
    @MainActor func stop() {
        stopped = true
        queue.async { [self] in
            timer?.cancel()
            for stream in streams {
                FSEventStreamStop(stream)
                FSEventStreamInvalidate(stream)
                FSEventStreamRelease(stream)
            }
            streams = []
        }
    }

    private static func real(_ path: String) -> String {
        guard let found = realpath(path, nil) else { return path }
        defer { free(found) }
        return String(cString: found)
    }

    private static func contains(_ folder: String, _ path: String) -> Bool { path == folder || path.hasPrefix(folder == "/" ? "/" : folder + "/") }

    private func watch(_ path: String) {
        // The stream keeps the watch alive until `stop`.
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                           retain: { UnsafeRawPointer(Unmanaged<FolderWatch>.fromOpaque($0!).retain().toOpaque()) },
                                           release: { Unmanaged<FolderWatch>.fromOpaque($0!).release() }, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, paths, flags, _ in
            let watch = Unmanaged<FolderWatch>.fromOpaque(info!).takeUnretainedValue()
            let paths = paths.assumingMemoryBound(to: UnsafePointer<CChar>.self)
            for index in 0..<count { watch.heard(String(cString: paths[index]), Int(flags[index])) }
        }
        let flags = kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer | kFSEventStreamCreateFlagWatchRoot
        guard let stream = FSEventStreamCreate(nil, callback, &context, [path] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
                                               0.05, FSEventStreamCreateFlags(flags)) else {
            NSLog("DocDazi: %@ cannot be watched", path)
            return
        }
        FSEventStreamSetDispatchQueue(stream, queue)
        guard FSEventStreamStart(stream) else {
            NSLog("DocDazi: %@ cannot be watched", path)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            return
        }
        streams.append(stream)
    }

    func heard(_ path: String, _ flags: Int) {
        // More changed at once than the system could list, or the folder itself was moved.
        if flags & (kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagRootChanged) != 0 {
            add(.files)
            add(.git)
        } else if let kind = kind(of: path) {
            add(kind)
        }
    }

    private func kind(of path: String) -> Kind? {
        for folder in records where Self.contains(folder, path) { return Self.isGitState(path.dropFirst(folder.count + 1)) ? .git : nil }
        guard Self.contains(root, path), path != root else { return nil }
        let parts = path.dropFirst(root == "/" ? 1 : root.count + 1).split(separator: "/")
        if let git = parts.firstIndex(of: ".git") { return Self.isGitState(parts[(git + 1)...].joined(separator: "/")[...]) ? .git : nil }
        return parts.contains { WorkspaceScanner.skipped.contains(String($0)) } ? .generated : .files
    }

    /// `path` is inside a `.git` folder. The names are those of the files the state of the tree depends on.
    private static func isGitState(_ path: Substring) -> Bool {
        !path.hasSuffix(".lock") && (path.hasPrefix("refs/") || ["index", "HEAD", "packed-refs", "info/exclude"].contains(path))
    }

    private func add(_ kind: Kind) {
        let now = Date()
        waiting[kind] = (waiting[kind]?.first ?? now, now)
        schedule()
    }

    private func due(_ kind: Kind) -> Date? {
        guard let (first, last) = waiting[kind] else { return nil }
        return kind == .generated ? last + Self.still : min(last + Self.settle, first + Self.longest)
    }

    private func schedule() {
        timer?.cancel()
        guard let next = [Kind.files, .git, .generated].compactMap(due).min() else { return }
        let work = DispatchWorkItem { [weak self] in self?.report() }
        timer = work
        queue.asyncAfter(deadline: .now() + max(0, next.timeIntervalSinceNow), execute: work)
    }

    private func report() {
        let now = Date()
        // The rest would be told a moment later, and reading once is enough.
        let generated = due(.generated).map { $0 <= now } == true
        let change = Change(files: waiting[.files] != nil || generated, git: waiting[.git] != nil)
        waiting[.files] = nil
        waiting[.git] = nil
        if generated { waiting[.generated] = nil }
        if change.files || change.git {
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.stopped else { return }
                self.tell(change)
            }
        }
        schedule()
    }
}

import AppKit
import SwiftUI

/// The tab that shows Git's history of the working folder: what it lists, what is chosen there and what is shown of it.
/// Not to be confused with the versions the app keeps itself (History.swift). Nothing here changes the repository.
@MainActor
final class GitHistory: ObservableObject {
    /// What comes back with the window.
    struct Saved: Codable, Equatable {
        /// None: the one that is checked out, whichever that is.
        var branch: String?
        /// Whose history is shown, inside the folder.
        var file: String?
    }

    enum Side: Equatable {
        case branch(String), commit(GitLog.Commit), present
    }

    struct Comparison: Equatable {
        var from: Side
        var to: Side
        /// All that differs, not only what `to` did itself.
        var all = false
        var isOfBranches: Bool {
            if case .branch(let from) = from, case .branch(let to) = to { return from != to }
            return false
        }
    }

    enum Chosen: Equatable { case work, commit(GitLog.Commit) }

    enum Day: Int { case today, yesterday, earlier }

    struct Row: Equatable {
        enum What: Equatable {
            case day(Day)
            case work
            case commit(GitLog.Commit)
            case file(GitLog.Entry)
            case end
        }
        /// The part of the line beside it.
        struct Wire: Equatable {
            var above = true
            var below = true
            /// The commit of a merge, on a second line; whether that goes on below.
            var inside = false
            var goesOn = false
            /// A merge that is open: the second line begins here.
            var opens = false
            /// A file under a merge that is open, or under a commit it brought in: its name stands beside the second line.
            var isBeside = false
        }
        let what: What
        /// None where commits are listed that do not follow each other.
        var wire: Wire?
        var isChosen = false
        /// How many commits a merge brought in.
        var count: Int?
        /// The day of the commit instead of its time: it is older, or another than the heading says.
        var showsDate = true
        /// For a file with the name of another in the list: as much of its folder as tells them apart.
        var folder: String?

        /// What it is, wherever it is listed.
        var key: String {
            switch what {
            case .day(let day): return "day \(day.rawValue)"
            case .work: return "work"
            case .commit(let commit): return commit.id
            case .file(let file): return "file " + file.path
            case .end: return "end"
            }
        }
        var canBeChosen: Bool {
            switch what {
            case .day, .end: return false
            default: return true
            }
        }
    }

    /// What is shown of a file.
    struct Shown {
        enum Content {
            /// Its text before and after; none on a side where it was not there.
            case text(old: String?, new: String?, changes: [LineChange]?, kind: DocumentKind)
            case picture(NSImage, says: String)
            case pdf(Data, says: String)
            case says(String)
        }
        let file: GitLog.Entry
        let content: Content
        /// The file has a page besides its lines.
        var isLaidOut: Bool { if case .text(_, _, _, let kind) = content { return ComparedPage.isLaidOut(kind) } else { return false } }
    }

    private static let stretch = 200

    let id = UUID()
    let folder: URL
    weak var bench: Workbench?

    @Published private(set) var repository: GitLog.Repository?
    /// Why there is nothing to see.
    @Published private(set) var trouble: String?
    /// The first answer is there.
    @Published private(set) var isLoaded = false
    /// The branch looked at; none for the one that is checked out.
    @Published private(set) var branch: String?
    /// The file whose history is listed.
    @Published private(set) var only: String?
    /// The text searched for; none while the box is not open.
    @Published var query: String? { didSet { if query != oldValue { search() } } }
    @Published private(set) var comparison: Comparison?
    /// The two that are compared have no common beginning.
    @Published private(set) var isApart = false
    /// What came before the chosen commit is not in this repository.
    @Published private(set) var isCut = false
    @Published private(set) var rows: [Row] = []
    @Published private(set) var chosen: Chosen?
    /// None while it is asked for.
    @Published private(set) var files: [GitLog.Entry]? { didSet { folders = Self.folders(of: files?.map(\.path) ?? []) } }
    private var folders: [String: String] = [:]
    @Published private(set) var file: GitLog.Entry?
    @Published private(set) var shown: Shown? { didSet { version += 1 } }
    /// Counts what was shown.
    private(set) var version = 0
    /// Line by line, for a file that also has a page.
    @Published var bySource = false
    /// Where the arrow keys are, by the key of a row.
    @Published private(set) var cursor: String?

    private var commits: [GitLog.Commit] = []
    private var next: GitLog.Next?
    private var isEnd = false
    private var counts: [String: Int] = [:]
    /// What merges brought in, for those that are open.
    private var opened: [String: GitLog.Part] = [:]
    /// What the search found; none while the list is that of a branch.
    private var found: GitLog.Part?
    /// Something was not committed yet.
    private var hasWork = false
    /// A stretch that is asked for already.
    private var asked = Set<String>()

    /// The tab is on the screen.
    private(set) var isOnScreen = false
    private var isStale = true
    private var number = 0
    private var lanes: [String: Int] = [:]
    private(set) lazy var page = HistoryPage(self)

    private var helper: SeenHelper { .shared }
    func t(_ key: String) -> String { AppPreferences.shared.t(key) }
    func t(_ key: String, _ values: CVarArg...) -> String { String(format: t(key), arguments: values) }

    init(_ folder: URL, saved: Saved = Saved(), in bench: Workbench) {
        self.folder = folder
        self.bench = bench
        branch = saved.branch
        only = saved.file
    }

    deinit {
        let helper = SeenHelper.shared, asked = GitLog.Asked(of: id.uuidString)
        Task.detached {
            // The helper may have ended before: then nothing runs either.
            do { let _: SeenHelper.Nothing? = try await helper.ask("git_stop", asked) } catch { NSLog("DocDazi: git: %@", error.localizedDescription) }
        }
    }

    var saved: Saved { Saved(branch: branch, file: only) }

    // MARK: Asking

    /// Nil when something else was asked in the same place meanwhile.
    private func ask<Value: Decodable>(_ lane: String, _ command: String, _ fields: (inout GitLog.Asked) -> Void = { _ in }) async throws -> Value? {
        number += 1
        let own = number
        lanes[lane] = own
        var asked = GitLog.Asked(folder: folder.standardizedFileURL.path, turn: .init(of: "\(id.uuidString):\(lane)", no: own))
        fields(&asked)
        do {
            let answer: Value = try await helper.ask(command, asked)
            return lanes[lane] == own ? answer : nil
        } catch {
            guard lanes[lane] == own, (error as? SeenHelper.Failure)?.code != "stale" else { return nil }
            throw error
        }
    }

    /// What is asked for in this place is wanted no longer.
    private func drop(_ lane: String) { lanes[lane] = nil }

    private func tell(_ error: Error) {
        let failure = error as? SeenHelper.Failure
        switch failure?.code {
        case "no-git"?: trouble = t("No se encontró Git en este equipo.")
        case "git"?: trouble = t("Git no pudo responder: %@", failure!.message)
        case "locked"?: trouble = t("Otra copia de DocDazi lo está usando.")
        default: trouble = t("No funciona el programa de DocDazi que lee el historial: %@", error.localizedDescription)
        }
        rows = []
        files = nil
        shown = nil
    }

    // MARK: The repository

    func appeared() {
        isOnScreen = true
        if isStale { Task { await refresh() } }
    }

    func disappeared() { isOnScreen = false }

    /// Something in the folder or in Git's records changed.
    func changed() async {
        isStale = true
        if isOnScreen { await refresh() }
    }

    var tip: String? { branch.flatMap(id(of:)) ?? (branch == nil ? repository?.head : nil) }
    private func id(of branch: String) -> String? { repository?.branches.first { $0.name == branch }?.id }
    /// The branch looked at is the one whose files are in the folder.
    private var isCheckedOut: Bool { branch == nil || branch == repository?.branch }
    /// The name of what is looked at: a branch, or the id of a commit that is checked out.
    var name: String { branch ?? repository?.branch ?? String(repository?.head?.prefix(7) ?? "") }

    /// Looks again. What is chosen and what is read stays as long as it is there.
    func refresh() async { await look() }
    private lazy var look = Merged { [weak self] in await self?.lookAgain() }

    private func lookAgain() async {
        isStale = false
        do {
            guard GitStatus.gitAvailable else { throw SeenHelper.Failure(code: "no-git", message: "") }
            guard let found: GitLog.Repository? = try await ask("repository", "git_repository") else { return }
            guard let found else {
                repository = nil
                isLoaded = true
                trouble = t("Esta carpeta no está en un repositorio de Git.")
                rows = []
                return
            }
            let before = tip, isFirst = !isLoaded || trouble != nil
            if repository != found { repository = found }
            if trouble != nil { trouble = nil }
            // It was deleted elsewhere.
            if let branch, id(of: branch) == nil { self.branch = nil }
            if let comparison, side(comparison.from) == nil || side(comparison.to) == nil { self.comparison = nil }
            guard let tip else {
                isLoaded = true
                (commits, rows, files, file, shown, chosen) = ([], [], nil, nil, nil, nil)
                return
            }
            // In a large folder Git takes long to tell that: the first time what the file tree knows will do until then.
            async let work = lookAtWork()
            if isFirst, let status = bench?.gitStatus { hasWork = status.containsChanges(folder) }
            if isFirst || tip != before { try await readLine(tip, keepsPlace: !isFirst) }
            isLoaded = true
            if isFirst || !isStillListed { chooseFirst() } else {
                list()
                if comparison != nil { await show(keepsFile: true) }
            }
            guard let found = try await work else { return }
            hasWork = found
            if !isStillListed { chooseFirst() } else {
                list()
                // A file may have been written again.
                if comparison == nil, chosen == .work { await show(keepsFile: true) }
            }
        } catch {
            isLoaded = true
            tell(error)
        }
    }

    /// A commit rather than what is not one yet.
    private func chooseFirst() {
        if comparison == nil { choose(commits.first.map(Chosen.commit) ?? (hasWork ? .work : nil)) }
    }

    /// Whether what is chosen can still be found.
    private var isStillListed: Bool {
        switch chosen {
        case nil: return comparison != nil || commits.isEmpty && !hasWork
        case .work?: return isCheckedOut && hasWork
        case .commit(let commit)?:
            return comparison != nil || commits.contains { $0.id == commit.id } || opened.contains { id, part in commits.contains { $0.id == id } && part.commits.contains { $0.id == commit.id } }
                || found?.commits.contains { $0.id == commit.id } == true
        }
    }

    /// Whether something is not committed. Nil when it was asked for again meanwhile.
    private func lookAtWork() async throws -> Bool? {
        guard let head = repository?.head else { return false }
        let found: GitLog.Compared? = try await ask("work", "git_compare") { $0.from = head; $0.own = false }
        return found.map { !$0.files.isEmpty }
    }

    /// The commits of the line, again as many as there were. False when another line was asked for meanwhile.
    @discardableResult
    private func readLine(_ tip: String, keepsPlace: Bool) async throws -> Bool {
        let count = keepsPlace ? max(Self.stretch, commits.count) : Self.stretch, path = only
        guard let line: GitLog.Line = try await ask("line", "git_line", { $0.from = tip; $0.path = path; $0.count = count }) else { return false }
        (commits, next, isEnd) = (line.commits, line.next, line.next == nil && line.cut)
        asked = []
        countMerged(from: tip, until: line.next?.from)
        return true
    }

    /// How many commits the merges of a stretch brought in, beside the rest: that may take longer.
    private func countMerged(from: String, until: String?) {
        guard only == nil else { return }
        Task {
            do {
                guard let found: [String: Int] = try await ask("merges/\(from)", "git_merges", { $0.from = from; $0.until = until }) else { return }
                counts.merge(found) { $1 }
                // The first time everything is put on the screen together.
                if isLoaded { list() }
            } catch { tell(error) }
        }
    }

    /// Near the end of what is there the next stretch is asked for.
    func reached(_ row: Int) {
        guard comparison == nil else { return }
        if let part = found {
            if row > rows.count - 60, let skip = part.next { search(from: skip) }
            return
        }
        if row > rows.count - 60, let next, asked.insert(next.from).inserted {
            let path = next.path
            Task {
                do {
                    guard let line: GitLog.Line = try await ask("line", "git_line", { $0.from = next.from; $0.path = path; $0.count = Self.stretch }) else { return }
                    commits += line.commits
                    (self.next, isEnd) = (line.next, line.next == nil && line.cut)
                    list()
                    countMerged(from: next.from, until: line.next?.from)
                } catch { tell(error) }
            }
        }
        // The end of what a merge brought in.
        if rows.indices.contains(row), case .commit(let commit) = rows[row].what, rows[row].wire?.inside == true, rows[row].wire?.goesOn == false,
           let (merge, part) = opened.first(where: { $0.value.commits.last?.id == commit.id }), let skip = part.next { open(merge, from: skip) }
    }

    // MARK: The list

    private func list() {
        var rows: [Row] = []
        /// The names below what is chosen; with one there is nothing to choose.
        func under(_ wire: Row.Wire?) {
            guard only == nil, let files, files.count > 1 else { return }
            rows += files.map { Row(what: .file($0), wire: wire, isChosen: $0 == file, folder: folders[$0.path]) }
        }
        if comparison != nil {
            self.rows = (files ?? []).map { Row(what: .file($0), isChosen: $0 == file, folder: folders[$0.path]) }
            return
        }
        let isFlat = only != nil || found != nil, listed = found?.commits ?? commits
        let hasWork = hasWork && !isFlat && isCheckedOut
        if hasWork {
            rows.append(Row(what: .work, wire: .init(above: false), isChosen: chosen == .work))
            if chosen == .work { under(.init()) }
        }
        let calendar = Calendar.current, now = Date()
        func day(_ commit: GitLog.Commit) -> Day {
            let date = Date(timeIntervalSince1970: TimeInterval(commit.time))
            return calendar.isDate(date, inSameDayAs: now) ? .today : date < now && calendar.isDateInYesterday(date) ? .yesterday : .earlier
        }
        var heading: Day?
        for (index, commit) in listed.enumerated() {
            let own = day(commit)
            // The clocks of others may be wrong: the headings only go back.
            let place = max(own.rawValue, heading?.rawValue ?? 0)
            if place != heading?.rawValue {
                heading = Day(rawValue: place)!
                rows.append(Row(what: .day(heading!), wire: isFlat ? nil : .init(above: index > 0 || hasWork, below: index > 0 || hasWork)))
            }
            let part = isFlat ? nil : opened[commit.id]
            let isLast = index == listed.count - 1 && next == nil && part == nil
            let isChosen = chosen == .commit(commit)
            rows.append(Row(what: .commit(commit), wire: isFlat ? nil : .init(above: index > 0 || hasWork, below: !isLast, opens: part != nil),
                            isChosen: isChosen, count: isFlat ? nil : counts[commit.id].flatMap { $0 > 0 ? $0 : nil }, showsDate: own.rawValue != place || own == .earlier))
            if isChosen { under(isFlat ? nil : .init(below: !isLast, goesOn: part != nil, isBeside: part != nil)) }
            guard let part else { continue }
            for (place, commit) in part.commits.enumerated() {
                let goesOn = place < part.commits.count - 1, isChosen = chosen == .commit(commit)
                rows.append(Row(what: .commit(commit), wire: .init(inside: true, goesOn: goesOn), isChosen: isChosen, showsDate: day(commit) == .earlier))
                if isChosen { under(.init(goesOn: goesOn, isBeside: true)) }
            }
        }
        if found == nil, isEnd { rows.append(Row(what: .end)) }
        if rows != self.rows { self.rows = rows }
    }

    /// For files that share their name, the end of the folder that no other of them has. One that is in no folder has none.
    static func folders(of paths: [String]) -> [String: String] {
        var found: [String: String] = [:]
        for same in Dictionary(grouping: paths, by: { ($0 as NSString).lastPathComponent }).values where same.count > 1 {
            var left = same.map { (path: $0, folders: $0.split(separator: "/").dropLast()) }, length = 1
            while !left.isEmpty {
                let ends = left.map { $0.folders.suffix(length).joined(separator: "/") }, times = Dictionary(ends.map { ($0, 1) }, uniquingKeysWith: +)
                for (file, end) in zip(left, ends) where times[end] == 1 || file.folders.count <= length { found[file.path] = end.isEmpty ? nil : end }
                left = zip(left, ends).filter { times[$1]! > 1 && $0.folders.count > length }.map(\.0)
                length += 1
            }
        }
        return found
    }

    /// Nothing is listed, and nothing is on its way.
    var isEmpty: Bool { isLoaded && rows.isEmpty && trouble == nil && !isSearching }
    @Published private(set) var isSearching = false

    /// Shows or hides what a merge brought in.
    func toggle(_ merge: GitLog.Commit) {
        if opened.removeValue(forKey: merge.id) != nil {
            // What was chosen inside is not to be seen any more.
            if !isStillListed { choose(.commit(merge)) } else { list() }
        } else { open(merge.id, from: 0) }
    }

    func isOpen(_ merge: GitLog.Commit) -> Bool { opened[merge.id] != nil }

    private func open(_ merge: String, from skip: Int) {
        guard asked.insert("\(merge) \(skip)").inserted else { return }
        Task {
            defer { asked.remove("\(merge) \(skip)") }
            do {
                guard let part: GitLog.Part = try await ask("merged/\(merge)", "git_merged", { $0.commit = merge; $0.skip = skip; $0.count = Self.stretch }) else { return }
                opened[merge] = GitLog.Part(commits: (skip > 0 ? opened[merge]?.commits ?? [] : []) + part.commits, next: part.next)
                list()
            } catch { tell(error) }
        }
    }

    // MARK: Search

    private func search() {
        let text = (query ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            drop("search")
            isSearching = false
            guard found != nil else { return }
            found = nil
            // One found inside a merge that is not open stands nowhere in the line.
            if isStillListed { list() } else { choose(commits.first.map(Chosen.commit)) }
            return
        }
        if only != nil {
            only = nil
            again()
        }
        isSearching = true
        search(from: 0)
    }

    private func search(from skip: Int) {
        guard let tip, let text = query?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty, skip == 0 || asked.insert("search \(skip)").inserted else { return }
        Task {
            do {
                guard let part: GitLog.Part = try await ask("search", "git_search", { $0.from = tip; $0.query = text; $0.skip = skip; $0.count = 100 }) else { return }
                if skip == 0 { asked = asked.filter { !$0.hasPrefix("search ") } }
                found = GitLog.Part(commits: (skip > 0 ? found?.commits ?? [] : []) + part.commits, next: part.next)
                isSearching = false
                list()
            } catch { isSearching = false; tell(error) }
        }
    }

    /// Commits to choose from, for one that is compared with another.
    func commits(like text: String) async throws -> [GitLog.Commit]? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let tip else { return commits }
        let part: GitLog.Part? = try await ask("choose", "git_search") { $0.from = tip; $0.query = text; $0.skip = 0; $0.count = 100 }
        return part?.commits
    }

    // MARK: Going somewhere

    /// Another branch, from its latest commit.
    func look(at branch: String?) {
        self.branch = branch == repository?.branch ? nil : branch
        query = nil
        only = nil
        comparison = nil
        again()
    }

    func showHistory(of path: String?) {
        guard path != only || comparison != nil else { return }
        query = nil
        only = path
        comparison = nil
        again()
    }

    /// The line from its beginning.
    private func again() {
        // What is still on its way is not of this one.
        drop("line")
        guard let tip else { return }
        Task {
            do {
                if try await readLine(tip, keepsPlace: false) { chooseFirst() }
            } catch { tell(error) }
        }
    }

    /// One step back; false when there is none.
    @discardableResult
    func back() -> Bool {
        if comparison != nil {
            comparison = nil
            choose(chosen)
        } else if only != nil { showHistory(of: nil) } else if query != nil { query = nil } else { return false }
        return true
    }

    // MARK: Comparing

    func id(of side: Side) -> String? {
        switch side {
        case .branch(let name): return id(of: name)
        case .commit(let commit): return commit.id
        case .present: return nil
        }
    }

    /// Nil when it is gone.
    private func side(_ side: Side) -> Side? {
        if case .branch(let name) = side, id(of: name) == nil { return nil }
        return side
    }

    func label(_ side: Side) -> String {
        switch side {
        case .branch(let name): return name
        case .commit(let commit): return commit.subject.isEmpty ? commit.short : commit.subject
        case .present: return t("Los archivos de ahora")
        }
    }

    /// The branch that is checked out with the one looked at, or with the one that was worked on last; as in the Windows app.
    func compareBranches() {
        guard let repository, let from = repository.branches.first(where: { $0.name == repository.branch }) ?? repository.branches.first(where: { $0.id == repository.head }) ?? repository.branches.first else { return }
        let others = repository.branches.filter { $0.name != from.name }
        let to = others.first { $0.name == branch } ?? others.filter { !$0.remote }.max { $0.time < $1.time }
        compare(Comparison(from: .branch(from.name), to: to.map { .branch($0.name) } ?? .present))
    }

    func compare(_ comparison: Comparison) {
        self.comparison = comparison
        isApart = false
        list()
        Task { await show() }
    }

    /// The older one first.
    func compare(_ a: GitLog.Commit, _ b: GitLog.Commit) {
        let places = [a, b].map { commit in commits.firstIndex { $0.id == commit.id } ?? -1 }
        let isLater = places.allSatisfy { $0 >= 0 } ? places[0] < places[1] : a.time > b.time
        compare(Comparison(from: .commit(isLater ? b : a), to: .commit(isLater ? a : b)))
    }

    // MARK: What is shown

    func choose(_ new: Chosen?) {
        chosen = new
        isCut = false
        cursor = new.map { if case .commit(let commit) = $0 { return commit.id } else { return "work" } }
        files = nil
        list()
        guard new != nil else {
            drop("show")
            (file, shown) = (nil, nil)
            return
        }
        Task { await show() }
    }

    func choose(_ file: GitLog.Entry) {
        cursor = "file " + file.path
        self.file = file
        list()
        Task {
            do { try await open(file) } catch { failed(error, file) }
        }
    }

    /// The files of what is chosen or compared, and the first of them.
    private func show(keepsFile: Bool = false) async {
        let before = keepsFile ? file?.path : nil
        // Something that takes long leaves nothing of the last one on the screen.
        let asks = number + 1
        if !keepsFile {
            Task {
                try? await Task.sleep(for: .milliseconds(300))
                if lanes["show"] == asks, shown != nil { shown = nil }
            }
        }
        do {
            var found: [GitLog.Entry]
            if let comparison {
                guard let from = id(of: comparison.from) else { return }
                let to = id(of: comparison.to), own = comparison.isOfBranches && !comparison.all && !isApart
                guard let answer: GitLog.Compared = try await ask("show", "git_compare", { $0.from = from; $0.to = to; $0.own = own }) else { return }
                if answer.apart {
                    // Then there is only all that differs.
                    isApart = true
                    return await show()
                }
                found = answer.files
            } else if case .commit(let commit)? = chosen {
                guard let answer: GitLog.Changed = try await ask("show", "git_commit", { $0.commit = commit.id }) else { return }
                found = answer.files
                isCut = answer.cut
                if only != nil, let path = commit.path { found = found.filter { $0.path == path } }
            } else {
                guard let head = repository?.head else { return }
                guard let answer: GitLog.Compared = try await ask("show", "git_compare", { $0.from = head; $0.own = false }) else { return }
                found = answer.files
            }
            files = found
            file = found.first { $0.path == before } ?? found.first
            if comparison != nil, !keepsFile { cursor = file.map { "file " + $0.path } }
            list()
            guard let file else { shown = nil; return }
            do { try await open(file) } catch { failed(error, file) }
        } catch { tell(error) }
    }

    private func failed(_ error: Error, _ file: GitLog.Entry) { shown = Shown(file: file, content: .says(t("No se puede mostrar este archivo: %@", error.localizedDescription))) }

    /// Whether the newer side is what is on the disk.
    var isPresent: Bool { comparison.map { $0.to == .present } ?? (chosen == .work) }

    private func open(_ file: GitLog.Entry) async throws {
        let isPresent = isPresent && file.state != .deleted
        func show(_ content: Shown.Content) { shown = Shown(file: file, content: content) }
        if file.kind == .submodule {
            drop("show")
            return show(.says(t("Es otro repositorio dentro de este. Solo se sabe que cambió.")))
        }
        let known = file.kind == .link ? .code(language: nil) : FileTypes.kind(of: URL(fileURLWithPath: file.path))
        if case .viewer(let viewer)? = known, viewer == .image || viewer == .pdf {
            let says = t(file.state == .added ? "Archivo nuevo" : file.state == .deleted ? "Este archivo se eliminó. Esto es lo que tenía" : "Cambió. Así es ahora")
            let bytes: Data
            if isPresent {
                // The turn of the last one is over as well.
                number += 1
                let own = number, url = folder.appendingPathComponent(file.path)
                lanes["show"] = own
                bytes = try await Task.detached { try Data(contentsOf: url) }.value
                guard lanes["show"] == own else { return }
            } else {
                guard let id = file.state == .deleted ? file.old : file.new, let answer: Data = try await ask("show", "git_bytes", { $0.object = id }) else { return }
                bytes = answer
            }
            if viewer == .pdf { return show(.pdf(bytes, says: says)) }
            return show(NSImage(data: bytes).map { .picture($0, says: says) } ?? .says(t("No es texto. Solo se sabe que cambió.")))
        }
        guard let found: GitLog.Versions = try await ask("show", "git_file", { asked in
            (asked.path, asked.old, asked.new, asked.disk) = (file.path, file.old, isPresent ? nil : file.new, isPresent)
        }) else { return }
        switch found.why {
        case .binary?: show(.says(t("No es texto. Solo se sabe que cambió.")))
        case .large?: show(.says(t("Ocupa más de 1 MB. Solo se sabe que cambió.")))
        case nil:
            let changes = found.rewritten ? nil : found.changes.map { LineChange(lines: $0.start..<$0.end, old: $0.oldStart..<$0.oldEnd) }
            let old = file.old == nil ? nil : found.old, new = file.state == .deleted ? nil : found.new
            // Looked at again, and nothing is new: what is selected in it stays.
            if let shown, shown.file == file, case .text(old, new, _, _) = shown.content { return }
            show(.text(old: old, new: new, changes: changes, kind: known ?? FileTypes.kind(of: URL(fileURLWithPath: file.path), source: file.state == .deleted ? found.old : found.new)))
        }
    }

    // MARK: With a file

    /// The file as it is now, when it is there.
    func present(_ file: GitLog.Entry) -> URL? {
        let url = folder.appendingPathComponent(file.path)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    func openPresent(_ file: GitLog.Entry) {
        guard let url = present(file), let bench else { return }
        DocumentRouter.shared.open(url, from: bench.focusedStore, newTab: true)
    }

    /// Whether the version on the screen of a file can be kept somewhere.
    func canSave(_ file: GitLog.Entry) -> Bool { file.kind == .file && (file.new ?? file.old != nil || present(file) != nil) }

    /// Asks where to, and whether something there may be replaced.
    func save(_ file: GitLog.Entry, ask: (NSSavePanel) -> URL? = { $0.runModal() == .OK ? $0.url : nil }) async {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = file.name
        panel.directoryURL = folder.appendingPathComponent(file.path).deletingLastPathComponent()
        let isPresent = isPresent && file.state != .deleted
        guard let target = ask(panel) else { return }
        do {
            if DocumentRouter.shared.all.contains(where: { $0.fileURL?.standardizedFileURL == target.standardizedFileURL }) {
                bench?.notify(t("“%@” está abierto. Ciérralo o elige otro nombre.", target.lastPathComponent))
                return
            }
            if isPresent {
                guard try DocumentActions.copy(folder.appendingPathComponent(file.path), to: target) else { return }
                SeenHelper.shared.made(target)
            } else {
                guard let id = file.state == .deleted ? file.old : file.new else { return }
                var asked = GitLog.Asked(folder: folder.standardizedFileURL.path)
                (asked.object, asked.to) = (id, target.path)
                let _: SeenHelper.Nothing? = try await helper.ask("git_save_version", asked)
            }
            bench?.refreshWorkspace()
        } catch { bench?.notify("\(t("No se pudo guardar")): \(error.localizedDescription)") }
    }

    func copyId(of commit: GitLog.Commit) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(commit.id, forType: .string)
        bench?.notify(t("Copiado: %@", commit.short))
    }
}

extension Workbench {
    var gitHistory: ReaderStore? { allStores.first { $0.gitHistory != nil } }

    /// The tab with Git's history, one for the window's folder; with `file` the history of that.
    func openGitHistory(of file: URL? = nil) {
        guard let workspace else { return }
        let path = file.flatMap(pathInFolder)
        if let open = gitHistory {
            focus(open)
            if let path { open.gitHistory?.showHistory(of: path) }
            return
        }
        let tab = focusedStore.canReuseForNewDocument ? focusedStore : newTab(after: focusedStore)
        tab.showGitHistory(GitHistory(workspace, saved: .init(file: path), in: self))
    }

    /// Of a file of the folder, inside it.
    func pathInFolder(_ file: URL) -> String? {
        guard let root = workspace?.standardizedFileURL.path, case let path = file.standardizedFileURL.path, path.hasPrefix(root + "/") else { return nil }
        return String(path.dropFirst(root.count + 1))
    }

    /// Whether Git knows something of a file.
    func hasGitHistory(_ file: URL) -> Bool {
        guard let gitStatus, pathInFolder(file) != nil else { return false }
        let state = gitStatus.state(of: file)
        return state != .untracked && state != .ignored
    }
}

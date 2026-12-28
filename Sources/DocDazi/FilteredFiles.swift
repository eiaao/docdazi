import Combine
import Foundation

/// The files of a window's folder, matched by the helper: what the filter shows, what the search box finds and how many
/// there are of each kind. It is the code of the Windows app (desktop/src-tauri: filter.rs), so both find the same.
/// The helper is given the list once; what it is asked after that is answered with places in it.
@MainActor
final class FilteredFiles: ObservableObject {
    /// The folder's files in the tree's order.
    struct List: Sendable {
        struct File: Sendable { let node: FileNode, folder: String }
        let version: Int
        let files: [File]
        let tree: [FileNode]

        init(_ tree: [FileNode], version: Int) {
            var files: [File] = []
            func walk(_ nodes: [FileNode], _ folder: String) {
                for node in nodes {
                    guard node.isDirectory else { files.append(File(node: node, folder: folder)); continue }
                    walk(node.children ?? [], folder.isEmpty ? node.name : folder + "/" + node.name)
                }
            }
            walk(tree, "")
            self.version = version
            self.files = files
            self.tree = tree
        }

        var paths: [String] { files.map { $0.folder.isEmpty ? $0.node.name : $0.folder + "/" + $0.node.name } }

        /// The tree with these files only, places in ascending order, and the folders they are in.
        func tree(of places: [Int]) -> [FileNode] {
            var at = 0, next = 0
            func walk(_ nodes: [FileNode]) -> [FileNode] {
                nodes.compactMap { node in
                    if node.isDirectory {
                        var kept = node
                        let children = walk(node.children ?? [])
                        kept.children = children
                        return children.isEmpty ? nil : kept
                    }
                    defer { at += 1 }
                    guard next < places.count, places[next] == at else { return nil }
                    next += 1
                    return node
                }
            }
            return walk(tree)
        }
    }

    /// A file that was found, and what matched in its name and in the folder before it: start, length, start, length…
    /// in UTF-16 units.
    struct Hit: Decodable, Equatable {
        let place: Int, name: [Int], folder: [Int]
        init(from decoder: Decoder) throws {
            var parts = try decoder.unkeyedContainer()
            place = try parts.decode(Int.self)
            name = try parts.decode([Int].self)
            folder = try parts.decode([Int].self)
        }
    }

    struct Found {
        let query: String, regex: Bool, filtered: Bool
        let list: List
        /// Nil: the expression cannot be read, often because it is still being written.
        let hits: [Hit]?
        func file(_ hit: Hit) -> List.File { list.files[hit.place] }
    }

    struct Counts: Decodable {
        private struct Pair<Key: Decodable>: Decodable {
            let key: Key, count: Int
            init(from decoder: Decoder) throws {
                var parts = try decoder.unkeyedContainer()
                key = try parts.decode(Key.self)
                count = try parts.decode(Int.self)
            }
        }
        private enum Key: String, CodingKey { case types, extensions, filters }

        let types: [FileGroup: Int]
        /// Those in the folder, the most frequent first.
        let extensions: [(name: String, count: Int)]
        /// For each filter asked about; nil where its rule cannot be read.
        let filters: [Int?]

        init(from decoder: Decoder) throws {
            let answer = try decoder.container(keyedBy: Key.self)
            types = Dictionary(uniqueKeysWithValues: try answer.decode([Pair<FileGroup>].self, forKey: .types).map { ($0.key, $0.count) })
            extensions = try answer.decode([Pair<String>].self, forKey: .extensions).map { ($0.key, $0.count) }
            filters = try answer.decode([Int?].self, forKey: .filters)
        }
    }

    /// The filter written in the menu.
    struct Draft: Equatable {
        /// That of the saved filter that is changed.
        var old: String?
        var name = ""
        var filter = FileFilter()
    }

    private weak var bench: Workbench?
    private let filters = FileFilters.shared
    private var watching: AnyCancellable?
    /// The helper knows the list of a window by this name.
    private let window = UUID().uuidString
    private var version = 0
    private var list: Task<List, Never>?
    private var sent: Task<Void, Error>?

    /// How many files the filter shows. Nil while none is on.
    @Published private(set) var shown: Int?
    /// All that would be shown without it.
    @Published private(set) var total = 0
    /// Why the helper cannot be asked. Everything is shown then.
    @Published private(set) var trouble: String?
    /// Until the first answer nothing is shown, rather than files the filter leaves out.
    @Published private(set) var isWaiting = false
    @Published var query = "" { didSet { if query != oldValue { search() } } }
    @Published var regex = false { didSet { if regex != oldValue { search() } } }
    @Published private(set) var found: Found?
    @Published private(set) var counts: Counts?
    @Published var isMenuOpen = false {
        didSet {
            guard isMenuOpen != oldValue else { return }
            draft = nil
            if isMenuOpen { recount() }
        }
    }
    @Published var draft: Draft? { didSet { if draft != oldValue { recount() } } }

    init(_ bench: Workbench) { self.bench = bench }

    var isSearching: Bool { !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    var used: FileFilters.Used { bench?.workspace.map(filters.used) ?? .init() }

    // MARK: The list

    /// Another folder, or none.
    func reset() {
        forget()
        list = nil
        sent = nil
        version += 1
        (query, regex, found, counts, shown, total, trouble, isMenuOpen) = ("", false, nil, nil, nil, 0, nil, false)
        isWaiting = used.filter.isOn
        // Changed here or in another window's menu.
        watching = filters.objectWillChange.sink { [weak self] in Task { @MainActor in self?.filtersChanged() } }
    }

    /// The window closes, or has another folder now.
    func forget() {
        guard list != nil else { return }
        let request = Listed(list: window, version: version)
        Task {
            do { let _: SeenHelper.Nothing? = try await SeenHelper.shared.ask("forget_files", request) } catch { NSLog("DocDazi: filter: %@", "\(error)") }
        }
    }

    /// The folder was read, or what is left out of it regardless of the filter has changed.
    func take(_ tree: [FileNode]) {
        version += 1
        let version = version
        let list = Task.detached(priority: .userInitiated) { List(tree, version: version) }
        self.list = list
        sent = nil
        filter()
        Task {
            let files = await list.value.files.count
            guard version == self.version else { return }
            total = files
            // Sent before it is asked for: the first key is as quick as the others.
            do { try await send(list.value) } catch { NSLog("DocDazi: filter: %@", "\(error)") }
        }
        search()
        recount()
    }

    private struct Listed: Encodable { let list: String, version: Int }
    private struct Sent: Encodable { let list: String, version: Int, files: [String] }

    private func send(_ list: List) async throws {
        if sent == nil {
            let window = window
            sent = Task.detached(priority: .userInitiated) {
                let _: SeenHelper.Nothing? = try await SeenHelper.shared.ask("list_files", Sent(list: window, version: list.version, files: list.paths))
            }
        }
        let sending = sent
        do { try await sending?.value } catch {
            // What failed is not waited for again: the next one asks anew.
            if sent == sending { sent = nil }
            throw error
        }
    }

    /// What is asked about a list, and the list its answer is about. Nil when there is another one by now.
    private func ask<Answer: Decodable>(_ command: String, _ fields: (Listed) -> some Encodable) async throws -> (List, Answer)? {
        guard let list = await self.list?.value else { return nil }
        var again = false
        while list.version == version {
            do {
                try await send(list)
                let answer: Answer = try await SeenHelper.shared.ask(command, fields(Listed(list: window, version: list.version)))
                return list.version == version ? (list, answer) : nil
            } catch let error as SeenHelper.Failure where !again && ["stopped", "unknown-list"].contains(error.code) {
                // Started again it has no list.
                guard list.version == version else { return nil }
                again = true
                sent = nil
            }
        }
        return nil
    }

    // MARK: The filter

    private struct Filtered: Decodable { let files: [Int]?, wrong: String? }
    private struct FilterFiles: Encodable { let list: String, version: Int, filter: FileFilter }
    /// The filter that was asked about last.
    private var applied: FileFilter?
    /// The one the tree shows now.
    private(set) var shownFilter: FileFilter?

    private func filtersChanged() {
        if used.filter != applied { filter(); search() }
        recount()
    }

    private func filter() {
        let filter = used.filter
        applied = filter
        guard filter.isOn else { showAll(); return }
        Task { await filtering() }
    }

    private func showAll() {
        shown = nil
        isWaiting = false
        bench?.showEverything()
    }

    private lazy var filtering = Merged { [weak self] in await self?.runFilter() }

    private func runFilter() async {
        let filter = used.filter
        guard filter.isOn else { return }
        do {
            guard let (list, answer) = try await ask("filter_files", { FilterFiles(list: $0.list, version: $0.version, filter: filter) }) as (List, Filtered)? else { return }
            guard let files = answer.files else { fail(AppPreferences.shared.t("La expresión no está terminada o tiene un error.")); return }
            let tree = await Task.detached(priority: .userInitiated) { list.tree(of: files) }.value
            // Another one is chosen, or there are other files: that is asked right after this.
            guard list.version == version, filter == used.filter else { return }
            (shown, shownFilter, isWaiting) = (files.count, filter, false)
            works()
            bench?.show(tree)
        } catch { fail(Self.why(error)) }
    }

    private func fail(_ why: String) {
        trouble = why
        showAll()
    }

    /// The helper answered. A filter that could not be asked about counts from now on.
    private func works() {
        guard trouble != nil else { return }
        trouble = nil
        if shown == nil { filter() }
    }

    private static func why(_ error: Error) -> String {
        let t = AppPreferences.shared.t
        switch (error as? SeenHelper.Failure)?.code {
        case "locked": return t("Otra copia de DocDazi está abierta y usa el programa que filtra.")
        case "stopped", "closed": return t("El programa que filtra se detiene una y otra vez.")
        default: return error.localizedDescription
        }
    }

    // MARK: The search box

    private struct Matches: Decodable { let hits: [Hit]?, wrong: String? }
    private struct FindFiles: Encodable { let list: String, version: Int, filter: FileFilter, query: String, regex: Bool }

    private func search() {
        guard isSearching else { found = nil; return }
        Task { await searching() }
    }

    private lazy var searching = Merged { [weak self] in await self?.runSearch() }

    private func runSearch() async {
        guard isSearching else { return }
        let query = query, regex = regex, filter = used.filter
        do {
            guard let (list, answer) = try await ask("find_files", { FindFiles(list: $0.list, version: $0.version, filter: filter, query: query, regex: regex) }) as (List, Matches)? else { return }
            // What was typed since is asked right after this. Until then the last answer is better than none.
            guard isSearching else { return }
            if answer.wrong == "rule" { fail(AppPreferences.shared.t("La expresión no está terminada o tiene un error.")); return }
            works()
            found = Found(query: query, regex: regex, filtered: filter.isOn, list: list, hits: answer.hits)
        } catch {
            trouble = Self.why(error)
            found = nil
        }
    }

    /// The first file of what is typed by now, also when that was only just typed.
    func first() async -> FileNode? {
        guard isSearching else { return nil }
        await searching()
        guard let found, let hit = found.hits?.first else { return nil }
        return found.file(hit).node
    }

    // MARK: The menu

    private struct CountFiles: Encodable { let list: String, version: Int, filters: [FileFilter] }

    private func recount() { if isMenuOpen { Task { await counting() } } }

    private lazy var counting = Merged { [weak self] in await self?.runCount() }

    /// How many each saved filter shows, and last the one that is written.
    private func runCount() async {
        guard isMenuOpen else { return }
        let asked = filters.saved.map(\.filter) + (draft.map { [$0.filter] } ?? [])
        do {
            guard let (_, answer) = try await ask("count_files", { CountFiles(list: $0.list, version: $0.version, filters: asked) }) as (List, Counts)? else { return }
            // Of others than those that are there now it would be put beside the wrong names.
            guard asked == filters.saved.map(\.filter) + (draft.map { [$0.filter] } ?? []) else { return }
            counts = answer
            works()
        } catch { (counts, trouble) = (nil, Self.why(error)) }
    }

    func count(of saved: FileFilters.Saved) -> Int? {
        guard let counts, let index = filters.saved.firstIndex(of: saved), index < counts.filters.count else { return nil }
        return counts.filters[index]
    }

    enum Fits: Equatable { case unknown, wrong, files(Int) }
    /// How many files fit what is written.
    var draftFits: Fits {
        guard draft != nil, let counts, counts.filters.count == filters.saved.count + 1 else { return .unknown }
        return counts.filters.last!.map(Fits.files) ?? .wrong
    }
}

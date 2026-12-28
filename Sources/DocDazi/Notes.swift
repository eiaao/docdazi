import AppKit
import SwiftUI

// Remarks on documents and handing them to an AI. The helper keeps them (desktop/src-tauri: inbox.rs, place.rs) and says
// where each belongs in the text as it is now; what a window does with them is here, as in the Windows app (notes.svelte.js).

/// What a remark is about, as it was when it was written. The helper fills in the lines and those around; all of it goes
/// back unchanged when a deleted remark is restored.
struct NotePlace: Codable, Equatable {
    struct Cell: Codable, Equatable { let column: Int, name: String, row: String }
    /// Lines from 0, `end` not included.
    var start: Int
    var end: Int
    /// The words that were selected, as they read on the page, and which one of the same words in those lines.
    var quote: String
    var nth = 0
    var heading = ""
    var cell: Cell?
    var lines: [String] = []
    var before: [String] = []
    var after: [String] = []
    var stale = false
    var lost = false
}

struct Note: Codable, Equatable, Identifiable {
    enum State: String, Codable { case draft, sent, got, replied, copied, solved }
    struct Message: Codable, Equatable { let ai: Bool, text: String, at: Int, event: String? }
    let id: Int
    let file: String
    let place: NotePlace
    let base: String
    /// The file may hold keys: only the lines are known.
    let secret: Bool
    let messages: [Message]
    let state: State
    let was: State?
    let round: Int
    /// The session it was handed to, what that was called, and in which batch.
    let to: String?
    let toName: String
    let batch: String?
    /// When it came to its state, in ms.
    let at: Int

    /// Handed on, and not answered yet.
    var isPending: Bool { state == .sent || state == .got }
}

struct NoteDraft: Decodable, Equatable {
    let file: String
    let place: NotePlace
    let secret: Bool
    var words: String
    var isEmpty: Bool { words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}

/// An AI that was heard of.
struct AISession: Decodable, Equatable {
    enum Presence: String, Decodable { case waiting, busy, unknown, away }
    let key: String
    let name: String
    /// As the system names it.
    var cwd: String
    let presence: Presence
    /// When it last came to rest, and when it was first heard of, in ms.
    let at: Int
    let since: Int
    var isThere: Bool { presence == .waiting || presence == .busy }
}

struct NoteBook: Decodable, Equatable {
    var rev = 0
    var connected = false
    var notes: [Note] = []
    var draft: NoteDraft?
    /// The AI chosen for a folder.
    var targets: [String: String] = [:]
    var sessions: [AISession] = []
    /// Batches that nobody took yet.
    var untaken: [String] = []
}

/// Where a remark is in the text as it is now.
struct FoundNote: Decodable, Equatable {
    enum Standing: String, Decodable { case same, changed, gone, lost }
    let standing: Standing
    let start: Int
    let end: Int
    let quoted: Bool
    let was: String
    let now: String
}

extension SeenHelper {
    struct HowToConnect: Decodable, Equatable {
        /// What Claude Code runs. `stays`: the app is not where it will be gone from, as on a disk image.
        let command: String
        let stays: Bool
    }
    private struct Ids: Encodable { let ids: [Int], lang: String }
    private struct Number: Encodable { let note: Int }
    private struct Words: Encodable { let words: String }
    private struct Edit: Encodable { let note: Int, words: String }
    private struct Solve: Encodable { let note: Int, solved: Bool }
    private struct Restore: Encodable { let note: Note }
    private struct Lang: Encodable { let lang: String }
    private struct Begin: Encodable { let path: String, text: String, place: NotePlace }
    private struct Locate: Encodable { let path: String, text: String }
    private struct HandOver: Encodable { let ids: [Int], to: String, lang: String }
    private struct Choose: Encodable { let folder: String, session: String }
    private struct Folders: Encodable { let folders: [String] }
    private struct Opened: Encodable { let name: String, opened: Bool }

    /// The folders that are open: the only ones the command line reaches.
    func open(_ folders: [String]) async throws { let _: Nothing? = try await ask("folders", Folders(folders: folders)) }
    /// Answers `News.open`.
    func opened(_ name: String, _ opened: Bool) async throws { let _: Nothing? = try await ask("opened", Opened(name: name, opened: opened)) }

    func notes(lang: String) async throws -> NoteBook { try await ask("notes_overview", Lang(lang: lang)) }
    func locateNotes(_ path: String, in text: String) async throws -> [Int: FoundNote] {
        let found: [String: FoundNote] = try await ask("locate_notes", Locate(path: path, text: text))
        return Dictionary(uniqueKeysWithValues: found.map { (Int($0.key)!, $0.value) })
    }
    func beginNote(_ path: String, _ text: String, _ place: NotePlace) async throws { let _: Nothing? = try await ask("begin_note", Begin(path: path, text: text, place: place)) }
    func addNote(_ words: String) async throws -> Note { try await ask("add_note", Words(words: words)) }
    func dropNoteDraft() async throws { let _: Nothing? = try await ask("drop_note_draft") }
    func editNote(_ id: Int, _ words: String) async throws { let _: Nothing? = try await ask("edit_note", Edit(note: id, words: words)) }
    func askAgain(_ id: Int, _ words: String) async throws { let _: Nothing? = try await ask("ask_again", Edit(note: id, words: words)) }
    func solveNote(_ id: Int, _ solved: Bool) async throws { let _: Nothing? = try await ask("solve_note", Solve(note: id, solved: solved)) }
    func removeNote(_ id: Int) async throws -> Note { try await ask("remove_note", Number(note: id)) }
    func restoreNote(_ note: Note) async throws { let _: Nothing? = try await ask("restore_note", Restore(note: note)) }
    func chooseAI(_ session: String, for folder: String) async throws { let _: Nothing? = try await ask("choose_ai", Choose(folder: folder, session: session)) }
    func handOver(_ ids: [Int], to session: String, lang: String) async throws { let _: Nothing? = try await ask("hand_over", HandOver(ids: ids, to: session, lang: lang)) }
    func notesAsText(_ ids: [Int], lang: String) async throws -> String { try await ask("notes_as_text", Ids(ids: ids, lang: lang)) }
    func notesCopied(_ ids: [Int]) async throws { let _: Nothing? = try await ask("notes_copied", Ids(ids: ids, lang: "en")) }
    func howToConnect() async throws -> HowToConnect { try await ask("how_to_connect") }

    /// The words of the remark being written, as far as they are. The app does not close before they are kept.
    func keepDraft(_ words: String) -> Task<Void, Error> {
        beforeClosing { let _: Nothing? = try await self.ask("keep_note_draft", Words(words: words)) }
    }
}

/// What became of the remarks that were handed on.
struct NoteProgress: Equatable {
    enum Kind {
        /// It is not known yet whether the AI from before the app started is still there.
        case looking
        /// Nobody took them yet and one waits; or it takes them when its work is done.
        case sending, queued
        /// It has them and has not said so; it said so.
        case taken, working
        /// Nobody took them; taken but never said to be received; received, then it stopped; no sign for long.
        case missed, unconfirmed, stopped, quiet
    }
    let kind: Kind
    let left: Int
    let name: String
    let ids: [Int]
    /// Now it is up to the user.
    var hasFailed: Bool { [.missed, .unconfirmed, .stopped, .quiet].contains(kind) }

    /// After this long without a sign from the AI something is said, ms.
    static let patience = (taken: 30_000, confirmed: 180_000, working: 600_000)
    /// What came to rest just now may still say that it received something.
    private static let just = 10_000

    /// Nil when none are under way. That something was received is only what the AI said it received.
    init?(_ notes: [Note], _ sessions: [AISession], untaken: [String], now: Int) {
        let pending = notes.filter(\.isPending)
        guard let first = pending.first else { return nil }
        let session = sessions.first { $0.key == first.to }
        let presence = session?.presence ?? .away, rest = session?.at ?? 0
        let batch = notes.filter { $0.batch == first.batch }
        let since = batch.map(\.at).max()!
        left = pending.count
        name = first.toName
        ids = pending.map(\.id)
        if presence == .unknown { kind = .looking; return }
        if let own = first.batch, untaken.contains(own) {
            kind = switch presence {
            case .away: .missed
            case .busy: .queued
            default: now - max(since, rest) > Self.patience.taken ? .missed : .sending
            }
            return
        }
        let received = pending.contains { $0.state == .got } || batch.contains { !$0.isPending }
        // It came to rest again after it had them.
        let rested = presence == .waiting && rest > since && now - rest > Self.just
        if presence == .away || rested { kind = received ? .stopped : .unconfirmed }
        else if !received { kind = now - max(since, rest) > Self.patience.confirmed ? .unconfirmed : .taken }
        else { kind = now - since > Self.patience.working ? .quiet : .working }
    }
}

/// The remarks as one window shows them: those of its folder and of the files in its tabs.
@MainActor
final class Notes: ObservableObject {
    @Published private(set) var book = NoteBook() { didSet { if book.notes != oldValue.notes || book.connected != oldValue.connected { showOnPages() } } }
    /// The column beside the text is open.
    @Published var isOpen = false { didSet { if isOpen != oldValue { showOnPages() } } }
    /// The remark gone to last.
    @Published private(set) var current: Int? { didSet { if current != oldValue { showOnPages() } } }
    /// How to connect an AI is shown.
    @Published var isConnecting = false
    /// Counts on while something is under way, for what is told after a while.
    @Published private var now = Notes.ms
    /// By file: where its remarks are in its text.
    @Published private var found: [String: Places] = [:]
    /// A remark to bring into view on its page, once it is known where it is.
    private(set) var request = (id: 0, note: 0)
    private(set) var compose: ComposePopover?

    private struct Places: Equatable { var text: String?, notes: [Int: FoundNote], rev: Int }
    private unowned let bench: Workbench
    private var helper: SeenHelper { .shared }
    private final class Typed {
        let words: String
        var isKept = false
        init(_ words: String) { self.words = words }
    }
    /// What was typed last: a look at the book that began before it was kept does not put older words back.
    private var typed: Typed?
    private var saving: DispatchWorkItem?
    private var locating: DispatchWorkItem?
    /// Where remarks are copied to.
    static var board = NSPasteboard.general

    init(_ bench: Workbench) { self.bench = bench }

    private func t(_ key: String) -> String { AppPreferences.shared.t(key) }
    private func t(_ key: String, _ values: CVarArg...) -> String { String(format: t(key), arguments: values) }
    private static var ms: Int { Int(Date().timeIntervalSince1970 * 1000) }
    /// AIs are written to in one of these.
    private var lang: String { AppPreferences.shared.resolvedLanguage == "zh-Hans" ? "zh" : "en" }

    // MARK: What there is

    static func isInside(_ path: String, _ folder: String) -> Bool { path == folder || path.hasPrefix(folder.hasSuffix("/") ? folder : folder + "/") }
    /// Without links, such as /tmp on macOS: an AI names its folder the way the system does. One that is gone stays as it is written.
    private static func real(_ path: String) -> String { (try? URL(fileURLWithPath: path).resourceValues(forKeys: [.canonicalPathKey]))?.canonicalPath ?? path }
    private func store(of file: String) -> ReaderStore? { bench.allStores.first { $0.fileURL?.standardizedFileURL.path == file } }

    /// The others wait until their folder is open.
    var mine: [Note] {
        guard !book.notes.isEmpty else { return [] }
        let folder = bench.workspace?.standardizedFileURL.path
        return book.notes.filter { note in folder.map { Self.isInside(note.file, $0) } ?? false || store(of: note.file) != nil }
    }
    var drafts: [Note] { mine.filter { $0.state == .draft } }
    /// Not solved: the number on the button.
    var count: Int { mine.count { $0.state != .solved } }
    var answered: Int { mine.count { $0.state == .replied } }
    var elsewhere: Int { book.notes.count { $0.state != .solved } - count }
    var progress: NoteProgress? { NoteProgress(mine, book.sessions, untaken: book.untaken, now: now) }
    var sessions: [AISession] { book.sessions.filter(\.isThere) }
    /// Sessions from before the app started: whether they are still there is known in a moment.
    var isLooking: Bool { sessions.isEmpty && book.sessions.contains { $0.presence == .unknown } }
    /// What an AI is chosen for.
    private var folder: String? { bench.workspace?.standardizedFileURL.path ?? mine.first.map { ($0.file as NSString).deletingLastPathComponent } }
    var target: AISession? { folder.flatMap { Self.target(book.sessions, chosen: book.targets[$0], folder: Self.real($0)) } }
    /// The user has to do with an AI: only then something shows by itself.
    var isEngaged: Bool { book.connected || !book.notes.isEmpty || book.draft != nil || !bench.changes.files.isEmpty }
    /// There is something for the column to show.
    var any: Bool { book.draft?.isEmpty == false || !mine.isEmpty }

    /// Who gets the remarks: the one chosen for the folder while it is there; the only one there is when it works in this
    /// folder; otherwise nobody, and the user chooses.
    static func target(_ sessions: [AISession], chosen: String?, folder: String) -> AISession? {
        let there = sessions.filter(\.isThere)
        if let own = there.first(where: { $0.key == chosen }) { return own }
        guard there.count == 1, isInside(there[0].cwd, folder) || isInside(folder, there[0].cwd) else { return nil }
        return there[0]
    }

    /// What a session is called; of several with one name also since when they are open.
    func name(of session: AISession) -> String {
        guard sessions.count(where: { $0.name == session.name }) > 1 else { return session.name }
        let time = Date(timeIntervalSince1970: Double(session.since) / 1000).formatted(.dateTime.hour().minute().locale(Locale(identifier: AppPreferences.shared.resolvedLanguage)))
        return t("%@, abierta a las %@", session.name, time)
    }

    func tick() { now = Self.ms }

    func refresh() async { await look() }
    private lazy var look = Merged { [weak self] in await self?.lookAtBook() }

    private func lookAtBook() async {
        // What is found from here on has the words that were kept.
        if typed?.isKept == true { typed = nil }
        var book: NoteBook
        do { book = try await helper.notes(lang: lang) } catch {
            // Asked for by nobody: who writes a remark is told.
            NSLog("DocDazi: notes: %@", error.localizedDescription)
            return
        }
        if let typed { book.draft?.words = typed.words }
        for index in book.sessions.indices { book.sessions[index].cwd = Self.real(book.sessions[index].cwd) }
        if book != self.book { self.book = book }
        now = Self.ms
        await locate()
    }

    /// What the user asked for: done, shown as it is then, and said when it fails.
    private func act(_ work: () async throws -> Void) async {
        do { try await work() } catch {
            let locked = (error as? SeenHelper.Failure)?.code == "locked"
            bench.notify("\(t("No se pudo hacer con las notas")): \(locked ? t("Otra copia de DocDazi las está usando.") : error.localizedDescription)")
        }
        await refresh()
    }

    // MARK: Where they are now

    /// Where the remarks of a document are in `text`; nil until that was looked up.
    func places(of store: ReaderStore, in text: String) -> [Int: FoundNote]? {
        guard let found = store.fileURL.flatMap({ found[$0.standardizedFileURL.path] }), found.text == text else { return nil }
        return found.notes
    }

    enum Whereabouts: Equatable { case missing, found(FoundNote) }
    func whereabouts(of note: Note) -> Whereabouts? {
        guard let found = found[note.file] else { return nil }
        return found.text == nil ? .missing : found.notes[note.id].map(Whereabouts.found)
    }

    /// Follows what is typed, and what other programs do to files that are not open.
    func textsChanged() {
        guard !book.notes.isEmpty else { return }
        locating?.cancel()
        let work = DispatchWorkItem { [weak self] in Task { await self?.locate() } }
        locating = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    func locate() async { await looksUp() }
    private lazy var looksUp = Merged { [weak self] in await self?.lookUp() }

    /// Looks up every remark in the text its file has: the one on screen, or the one on disk.
    private func lookUp() async {
        var next: [String: Places] = [:]
        let rev = book.rev
        for file in Set(mine.filter { $0.state != .solved }.map(\.file)) {
            // It is not there any more, or not a text: as good as gone, until it changes.
            let text: String? = if let store = store(of: file) { store.source } else { await Task.detached { Self.read(file) }.value }
            guard let text else { next[file] = Places(text: nil, notes: [:], rev: rev); continue }
            if let before = found[file], before.rev == rev, before.text == text { next[file] = before; continue }
            do { next[file] = Places(text: text, notes: try await helper.locateNotes(file, in: Self.lines(text)), rev: rev) }
            catch { NSLog("DocDazi: notes: %@", error.localizedDescription); next[file] = found[file] }
        }
        guard next != found else { return }
        found = next
        showOnPages()
    }

    /// The other documents follow when they are shown.
    func showOnPages() { for pane in bench.panes { pane.selected.controller.notesChanged() } }

    /// The lines of a text the way the helper counts them.
    nonisolated static func lines(_ text: String) -> String { text.utf8.contains(UInt8(ascii: "\r")) ? text.replacingOccurrences(of: "\r\n", with: "\n") : text }

    private nonisolated static func read(_ file: String) -> String? {
        do { return FileTypes.decode(try Data(contentsOf: URL(fileURLWithPath: file)))?.text } catch { return nil }
    }

    // MARK: Writing one

    /// Opens the window to write a remark in. `target`: what about, when that is known already.
    func write(on store: ReaderStore? = nil, _ target: NoteTarget? = nil) async {
        let store = store ?? bench.focusedStore
        guard store.kind.viewer == nil, !store.isBlank else { return }
        guard let url = store.fileURL else { bench.notify(t(store.isReadOnly ? "Solo se pueden escribir notas en archivos de tu Mac." : "Guarda primero el documento para escribir notas.")); return }
        guard !store.showsOnlyLogEnd else { bench.notify(t("De este registro solo se cargó el final: aquí no se sabe de qué línea es.")); return }
        guard let target = target ?? store.controller.noteTarget else {
            bench.notify(t(store.controller.hasUnknownSelection ? "Aquí no se sabe de qué línea es. Selecciónalo en el código fuente." : "Selecciona primero el texto, o haz clic en una celda."))
            return
        }
        // One without words makes room for this one.
        compose?.close()
        let file = url.standardizedFileURL.path
        await act {
            if let draft = book.draft, !draft.isEmpty {
                if draft.file != file || draft.place.start != target.place.start { bench.notify(t("Termina primero la nota que tenías a medias.")) }
            } else { try await helper.beginNote(file, Self.lines(target.text), target.place) }
        }
        if book.draft != nil { compose(at: target.rect, of: target.view) }
    }

    /// Shows the window with the remark being written.
    func compose(at rect: NSRect, of view: NSView) {
        guard view.window != nil else { return }
        compose = ComposePopover(self, at: rect, of: view)
        objectWillChange.send()
    }

    /// What is typed is kept while it is typed.
    func type(_ words: String) {
        book.draft?.words = words
        typed = Typed(words)
        saving?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.keep() }
        saving = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }

    func keep() {
        saving?.cancel()
        guard let typed, !typed.isKept else { return }
        let kept = helper.keepDraft(typed.words)
        Task {
            do {
                try await kept.value
                typed.isKept = true
            } catch { await act { throw error } }
        }
    }

    /// Its window closed; words stay as a draft.
    func closed(_ popover: ComposePopover) {
        guard compose === popover else { return }
        compose = nil
        objectWillChange.send()
        if book.draft?.isEmpty == false { keep() } else if book.draft != nil { Task { if compose == nil { await drop() } } }
    }

    func drop() async {
        forgetTyped()
        book.draft = nil
        compose?.close()
        await act { try await helper.dropNoteDraft() }
    }

    private func forgetTyped() { saving?.cancel(); typed = nil }

    /// The draft is done.
    func add() async {
        guard let draft = book.draft, !draft.isEmpty else { return }
        await act {
            let note = try await helper.addNote(draft.words)
            forgetTyped()
            book.draft = nil
            current = note.id
            compose?.close()
        }
        guard book.draft == nil else { return }
        // In a narrow pane the column would lie over the text.
        if bench.columnFits { isOpen = true }
        else if !isOpen { bench.notify(t("Nota añadida"), action: (t("Ver"), { [weak self] in self?.isOpen = true })) }
    }

    // MARK: One that is there

    func edit(_ id: Int, _ words: String) async { await act { try await helper.editNote(id, words) } }
    func askAgain(_ id: Int, _ words: String) async { await act { try await helper.askAgain(id, words) } }
    func reopen(_ id: Int) async { await act { try await helper.solveNote(id, false) } }

    func solve(_ id: Int) async {
        await act {
            try await helper.solveNote(id, true)
            bench.notify(t("Nota %d resuelta", id), action: (t("Deshacer"), { [weak self] in Task { await self?.reopen(id) } }))
        }
    }

    func remove(_ id: Int) async {
        await act {
            let note = try await helper.removeNote(id)
            bench.notify(t("Nota borrada"), action: (t("Deshacer"), { [weak self] in Task { await self?.act { try await SeenHelper.shared.restoreNote(note) } } }))
        }
    }

    /// Shows the place in the document.
    func go(to note: Note) {
        current = note.id
        let place = whereabouts(of: note)
        if place == .missing { bench.notify(t("El archivo ya no está")); return }
        DocumentRouter.shared.open(URL(fileURLWithPath: note.file), from: bench.focusedStore)
        guard let store = store(of: note.file) else { return }
        if case .found(let found) = place, found.standing != .lost {
            store.jump(toSource: TextLines(store.source).characters(of: found.start..<found.end).location)
            request = (request.id + 1, note.id)
        }
        store.controller.notesChanged()
    }

    /// Shows a remark in the column.
    func show(_ id: Int) {
        isOpen = true
        current = id
    }

    // MARK: Handing on

    func choose(_ session: String) async {
        guard let folder else { return }
        await act { try await helper.chooseAI(session, for: folder) }
    }

    /// What the AI reads is the file: what was typed here is saved first. False when that was called off.
    private func areSaved(_ ids: [Int]) -> Bool {
        Set(mine.filter { ids.contains($0.id) }.map(\.file)).allSatisfy { file in
            guard let store = store(of: file), store.isDirty else { return true }
            return store.save() && !store.isDirty
        }
    }

    /// What the main button is about: the drafts, or once more those that did not arrive.
    private var toHandOver: [Int] { progress?.ids ?? drafts.map(\.id) }

    /// The main button: to the AI, or to the clipboard when there is none.
    func send() async {
        if let progress, !progress.hasFailed { return }
        let ids = toHandOver
        guard !ids.isEmpty else { if any { isOpen = true }; return }
        isOpen = true
        guard !sessions.isEmpty else { if progress == nil { await copy() }; return }
        guard let target else { bench.notify(t("Elige primero a qué IA")); return }
        guard areSaved(ids) else { return }
        await act { try await helper.handOver(ids, to: target.key, lang: lang) }
    }

    func copy() async {
        let ids = toHandOver
        guard !ids.isEmpty, areSaved(ids) else { return }
        await act {
            let text = try await helper.notesAsText(ids, lang: lang)
            Self.board.clearContents()
            Self.board.setString(text, forType: .string)
            try await helper.notesCopied(ids)
            bench.notify(ids.count == 1 ? t("1 nota copiada: pégala en tu IA") : t("%d notas copiadas: pégalas en tu IA", ids.count))
        }
    }

    /// One sentence to give to the AI, which then connects itself: it shows what it would write before it does.
    func connectText(_ how: SeenHelper.HowToConnect) -> String {
        "\(t("Conecta DocDazi con este Claude Code. Ejecuta:"))\n\(how.command)\n\(t("El comando solo muestra lo que escribiría y dónde. Enséñamelo tal cual y, cuando te diga que sí, ejecuta el mismo comando con --yes al final."))"
    }

    func copyConnectText(_ how: SeenHelper.HowToConnect) {
        Self.board.clearContents()
        Self.board.setString(connectText(how), forType: .string)
        isConnecting = false
        bench.notify(t("Copiado: pégalo en tu conversación con Claude Code"))
    }

    // MARK: What an AI asks for

    /// `docdazi open`: who is typing here is not interrupted. `inFront`: the user is in this window.
    func openForAI(_ url: URL, inFront: Bool) {
        let path = url.standardizedFileURL.path
        if store(of: path) === bench.focusedStore { return }
        if let store = store(of: path) { if !inFront { bench.focus(store) } } else { bench.open(url, behind: inFront) }
        guard inFront else { return }
        bench.notify(t("La IA abrió %@", url.lastPathComponent), action: (t("Ver"), { [weak self] in
            guard let self, let store = store(of: path) else { return }
            bench.focus(store)
        }))
    }
}

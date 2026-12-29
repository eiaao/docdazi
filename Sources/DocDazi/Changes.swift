import AppKit
import SwiftUI

/// Runs a job one at a time. Calls made while it runs share one more run after it, so what a call waits for is never
/// older than the call.
@MainActor
final class Merged {
    private let job: () async -> Void
    private var running: Task<Void, Never>?
    private var next: Task<Void, Never>?

    init(_ job: @escaping () async -> Void) { self.job = job }

    func callAsFunction() async {
        guard let running else {
            let task = Task { await job(); self.running = nil }
            self.running = task
            await task.value
            return
        }
        if next == nil {
            next = Task {
                await running.value
                next = nil
                await self()
            }
        }
        await next?.value
    }
}

/// What a window says for a moment at its lower edge, with a way to take it back.
struct Notice: Identifiable {
    let id = UUID()
    let text: String
    var action: (label: String, run: () -> Void)?
}

/// The files of the working folder that other programs changed since the user looked at them, going through their
/// changes one by one, and saying "seen".
@MainActor
final class Changes: ObservableObject {
    /// In the tree's order.
    @Published var files: [UnseenFile] = [] {
        didSet { byPath = Dictionary(files.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first }) }
    }
    /// Another branch was checked out since everything was seen.
    @Published private(set) var switched = false
    /// The last of them was seen just now.
    @Published var finished = false
    private var byPath: [String: UnseenFile] = [:]
    /// The last failure shown: a full disk is not told again with every change.
    private var told: String?
    weak var bench: Workbench?
    /// What the window says of the last step, with the way back.
    var said: Notice?
    var typing: NSObjectProtocol?
    /// Where it is there. Throws where there is none.
    var toTrash: (URL) throws -> URL = { url in
        var bin: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &bin)
        guard let bin = bin as URL? else { throw CocoaError(.featureUnsupported) }
        return bin
    }
    var helper: SeenHelper { .shared }
    func t(_ key: String) -> String { AppPreferences.shared.t(key) }

    init(_ bench: Workbench) { self.bench = bench }
    deinit { if let typing { NotificationCenter.default.removeObserver(typing) } }

    func of(_ url: URL?) -> UnseenFile? { url.flatMap { byPath[$0.standardizedFileURL.path] } }

    /// Another folder is opened: what was done in this one stays.
    func reset() {
        bench?.undoManager.removeAllActions(withTarget: self)
        if !files.isEmpty { files = [] }
        if switched { switched = false }
        if finished { finished = false }
    }

    // MARK: The list

    func refresh() async { await look() }
    private lazy var look = Merged { [weak self] in await self?.lookAtFolder() }

    private func lookAtFolder() async {
        guard let bench, let folder = bench.workspace, AppPreferences.shared.tracksChanges else { reset(); compareShown(); return }
        await helper.noted()
        let start = helper.now()
        let found: Unlooked
        do { found = try await helper.unseenFiles(in: folder) } catch {
            guard bench.workspace == folder, (error as? SeenHelper.Failure)?.code != "not-found" else { return }
            tell(error)
            return
        }
        told = nil
        guard bench.workspace == folder else { return }
        if let trouble = found.trouble { bench.notify("\(t(Self.troubles[trouble.code] ?? "No se pueden seguir los cambios de esta carpeta")) (\(trouble.message))") }
        // What the app wrote while the helper was looking may show there though it is noted by now. It keeps its place and is looked at once more.
        let own = found.files.filter { helper.wrote($0.url, since: start) }
        let list = own.isEmpty ? found.files : found.files.compactMap { file in own.contains(file) ? byPath[file.path] : file }
        if !own.isEmpty { Task { await refresh() } }
        if !list.isEmpty, finished { finished = false }
        if switched != found.switched { switched = found.switched }
        // The same: nothing that lists them starts over.
        guard list != files else { return }
        files = list
        bench.notes.showOnPages()
        compareShown()
    }

    /// The documents on the screen are compared at once, the others when they are shown.
    private func compareShown() {
        guard let bench else { return }
        bench.allStores.forEach { $0.changesStale = true }
        for pane in bench.panes { Task { await pane.selected.refreshLineChanges() } }
    }

    private static let troubles = [
        "damaged": "No se pudo leer lo que habías visto de esta carpeta. Se ha apartado y se empieza de nuevo desde ahora.",
        "unwritten": "No se pudo anotar que ya viste lo que guardaste. Puede aparecer como un cambio.",
        "secret": "No se pudo borrar el texto guardado antes de un archivo con claves. Se intentará al volver a abrir la carpeta.",
        "unread": "El texto anterior de un archivo está dañado y no se puede mostrar."
    ]

    func tell(_ error: Error) {
        let failure = error as? SeenHelper.Failure
        // That it stopped is told on its own, once.
        if failure?.code == "stopped" || failure?.code == "closed" { return }
        let why = failure?.code == "locked" ? t("Otra copia de DocDazi ya los está siguiendo.") : error.localizedDescription
        let text = "\(t("No se pueden seguir los cambios de esta carpeta")): \(why)"
        if text != told { bench?.notify(text) }
        told = text
    }

    /// What the helper says without having been asked.
    func heard(_ news: SeenHelper.News) {
        switch news {
        case .stopped(again: true):
            bench?.notify(t("El programa que sigue los cambios se cerró solo y se ha vuelto a abrir."))
            Task { await refresh() }
        case .stopped(again: false):
            bench?.notify(t("El programa que sigue los cambios se cierra una y otra vez. No se siguen hasta que vuelvas a abrir DocDazi."))
        case .unwritten(let error):
            // That nothing can be followed says it all, and is told once.
            if let code = (error as? SeenHelper.Failure)?.code, ["stopped", "closed", "locked"].contains(code) {
                if bench?.workspace != nil { tell(error) }
                return
            }
            bench?.notify("\(t(Self.troubles["unwritten"]!)) (\(error.localizedDescription))")
        case .notesChanged, .open: break
        }
    }

    // MARK: Going through them

    /// The one after (or before) a file, around the end; nil when there is no other.
    func beside(_ url: URL?, _ by: Int = 1) -> UnseenFile? {
        guard let path = url?.standardizedFileURL.path, let at = files.firstIndex(where: { $0.path == path }) else { return by > 0 ? files.first : files.last }
        return files.count > 1 ? files[(at + by + files.count) % files.count] : nil
    }

    static func subject(of store: ReaderStore) -> URL? { store.fileURL ?? store.earlier?.url }

    func tab(of file: UnseenFile) -> ReaderStore? {
        bench?.allStores.first { store in
            if let earlier = store.earlier { return earlier.gone && earlier.url.standardizedFileURL.path == file.path }
            return store.fileURL?.standardizedFileURL.path == file.path
        }
    }

    /// Shows a file at its first change, or its last, or the one that begins at a line of the earlier text. One that is gone shows what it was.
    func open(_ file: UnseenFile, last: Bool = false, at line: Int? = nil) async {
        guard let bench else { return }
        if file.state != .deleted {
            DocumentRouter.shared.open(file.url, from: bench.focusedStore)
        } else if let open = tab(of: file) {
            bench.focus(open)
        } else if let folder = bench.workspace {
            do {
                let was = try await helper.compare(file.url, in: folder, hash: "", text: nil)
                showEarlier(was.old ?? "", of: file.url, gone: true)
            } catch { tell(error); return }
        }
        // Open in another window, or it could not be read: that was said.
        guard let tab = tab(of: file), tab === bench.focusedStore else { return }
        await tab.refreshLineChanges()
        guard let changes = tab.lineChanges?.changes else { return }
        if let line { tab.goToChange(changes.lastIndex { $0.old.lowerBound <= line } ?? 0, quietly: true) } else { tab.goToChange(last ? max(0, changes.count - 1) : 0) }
    }

    private func showEarlier(_ text: String, of url: URL, gone: Bool) {
        guard let bench else { return }
        let tab = bench.focusedStore.canReuseForNewDocument ? bench.focusedStore : bench.newTab(after: bench.focusedStore)
        tab.showEarlier(text, of: url, gone: gone)
    }

    /// The whole earlier text of a file that was written anew.
    func showOld(of store: ReaderStore) {
        guard let url = store.fileURL, let old = store.lineChanges?.old else { return }
        showEarlier(old, of: url, gone: false)
    }

    /// The next change, or the one before; after the last of a file the next file.
    func step(_ by: Int) async {
        guard let bench else { return }
        let store = bench.focusedStore
        if !store.prefs.showsLineChanges { store.prefs.showsLineChanges = true }
        let result = store.lineChanges
        if let result {
            let count = store.changesOffPage ? 0 : result.changes.count
            let to = store.changeAt.map { $0 + by } ?? (count > 0 && by > 0 ? 0 : -1)
            if to >= 0, to < count { store.goToChange(to); return }
        }
        if let next = beside(Self.subject(of: store), by) { await open(next, last: by < 0) }
        else { bench.notify(t(result == nil ? "No hay cambios sin ver" : by > 0 ? "Es el último cambio" : "Es el primer cambio")) }
    }

    // MARK: Seen

    /// What is on screen of the shown file was seen; on to the next. What another program writes meanwhile stays to be seen.
    func see(_ store: ReaderStore) async {
        guard store.mode == .read, store.lineChanges != nil, let subject = Self.subject(of: store) else { return }
        if store.fileURL != nil, store.isDirty, !store.save() { return }
        // The file was read again and the marks are still to come: they are looked at first.
        guard store.changesAreCurrent else { await store.refreshLineChanges(); return }
        let next = beside(subject)
        do {
            guard let looked = try await store.looked() else { return }
            try await mark([looked], subject)
        } catch { tell(error); return }
        say(finished ? t("Ya viste todos los cambios") : String(format: t("Visto: %@"), subject.lastPathComponent))
        if let next { await open(next) }
    }

    /// All files in the list, as they are listed.
    func seeAll() async {
        let count = files.count
        do { try await mark(files.map { SeenHelper.Looked(path: $0.path, hash: $0.hash, text: nil) }, nil) } catch { tell(error); return }
        say(count == 1 ? t("1 archivo marcado como visto") : String(format: t("%d archivos marcados como vistos"), count))
    }

    private func mark(_ looked: [SeenHelper.Looked], _ subject: URL?) async throws {
        // Of many, some may have been noted when it fails.
        defer { Task { await refresh() } }
        remember(Step(what: .seen(looked), file: subject, id: try await helper.see(looked)))
        forget(Set(looked.map(\.path)))
    }

    /// All that was seen, in every folder, was forgotten. This one starts again from how it is now.
    func forgotten() async {
        await refresh()
        if finished { finished = false }
    }
}

import AppKit

/// What puts a whole file back, by how it changed.
enum WholeFile {
    case restore, recreate, remove, rename

    /// Nil when nothing of it was kept to put back.
    init?(_ state: SeenState, _ why: Unshown?) {
        switch state {
        case .new: self = .remove
        case .renamed: self = .rename
        case .deleted where why == nil: self = .recreate
        case .changed where why == nil: self = .restore
        default: return nil
        }
    }

    var label: String {
        switch self {
        case .restore: "Restaurar archivo"
        case .recreate: "Recuperar este archivo"
        case .remove: "Eliminar este archivo"
        case .rename: "Volver al nombre anterior"
        }
    }
    /// Said of a file once it was done.
    var done: String {
        switch self {
        case .restore: "%@ restaurado"
        case .recreate: "%@ recuperado"
        case .remove: "%@ está en la Papelera"
        case .rename: "%@ vuelve a llamarse así"
        }
    }
}

/// Something done to what other programs changed, which can be taken back and then done again.
@MainActor
final class Step {
    enum What { case seen([SeenHelper.Looked]), place(LineChange), file(WholeFile) }
    let what: What
    /// The file as it was in the list; nil when it was about all of them.
    let file: URL?
    /// What the helper knows it by.
    let id: Int
    /// What the list said of the file, and where.
    let entry: (file: UnseenFile, at: Int)?
    /// Where the file is since, when that is somewhere else: under its earlier name, or in the Trash.
    var moved: URL?

    init(what: What, file: URL?, id: Int, entry: (file: UnseenFile, at: Int)? = nil, moved: URL? = nil) {
        self.what = what
        self.file = file
        self.id = id
        self.entry = entry
        self.moved = moved
    }
}

/// Putting back what other programs changed: a place, a row of a table, or a whole file. The helper writes, and only when
/// the file is still the one on the screen. Every step is taken back in its turn, with what was typed in the window.
extension Changes {
    // MARK: Putting back

    func putBack(_ spot: PageChanges.Spot, on store: ReaderStore) { putBack(spot.change, on: store) }

    /// A place, or a row of one.
    func putBack(_ change: LineChange, on store: ReaderStore) {
        guard let url = store.fileURL, let result = store.lineChanges, store.changesAreCurrent else { wentOn(store.fileURL); return }
        guard result.textVersion == store.textVersion else {
            // Something was typed just now: the place is where it is in the text of now.
            Task {
                await store.refreshLineChanges()
                guard let now = store.lineChanges, now.textVersion == store.textVersion,
                      let same = (now.changes + now.changes.flatMap(\.rows)).first(where: { $0.old == change.old && $0.lines.count == change.lines.count }) else { return }
                putBack(same, on: store)
            }
            return
        }
        putBackNow(change, on: store, url)
    }

    /// The place is one of the text as it is.
    private func putBackNow(_ change: LineChange, on store: ReaderStore, _ url: URL) {
        attempt(url) { folder in
            let hash = try store.settled()
            try History.keep(store.source, of: url)
            let asked = SeenHelper.Target(url, in: folder, hash: hash, encoding: store.encoding)
            let done = try helper.now { try await $0.restore(change, asked) }
            let next = beside(url)
            remember(Step(what: .place(change), file: url, id: done.step, entry: listed(url)))
            show(done.document, done.compared, of: url)
            guard let left = store.lineChanges else { leave(url, saying: String(format: t("%@ restaurado por completo"), url.lastPathComponent), next); return }
            say(t("Cambio restaurado"))
            if let at = files.firstIndex(where: { $0.path == url.standardizedFileURL.path }) { files[at] = files[at].with(left) }
            if !left.changes.isEmpty { store.goToChange(left.changes.firstIndex { $0.old.lowerBound >= change.old.lowerBound } ?? 0, quietly: true) }
        }
        Task { await refresh() }
    }

    /// All of a file: its text, the file itself, or its name. One that is new goes to the Trash.
    func putBack(_ file: UnseenFile) {
        guard let whole = WholeFile(file.state, file.why) else { return }
        attempt(file.url) { folder in
            let store = stores(of: file.url).first, hash = try store?.settled() ?? file.hash, next = beside(file.url), entry = listed(file.url)
            let asked = SeenHelper.Target(file.url, in: folder, hash: hash, encoding: store?.encoding, state: file.state)
            var name = file.url.lastPathComponent
            switch whole {
            case .restore:
                try keepVersion(of: file.url)
                let done = try helper.now { try await $0.restore(asked) }
                remember(Step(what: .file(whole), file: file.url, id: done.step, entry: entry))
                show(done.document, done.compared, of: file.url)
            case .recreate:
                let done = try helper.now { try await $0.restore(asked) }
                remember(Step(what: .file(whole), file: file.url, id: done.step, entry: entry))
                helper.touched(file.url)
                // What it was is shown already: from now on it is the file.
                for shown in everywhere where shown.earlier.map({ $0.gone && $0.url.standardizedFileURL == file.url.standardizedFileURL }) == true { shown.open(file.url) }
            case .rename:
                let done = try helper.now { try await $0.restore(asked) }
                guard let path = done.path else { return }
                let url = URL(fileURLWithPath: path, isDirectory: false)
                remember(Step(what: .file(whole), file: file.url, id: done.step, entry: entry, moved: url))
                follow(from: file.url, to: url)
                name = url.lastPathComponent
            case .remove:
                guard let hash else { throw SeenHelper.Failure.wentOn }
                let (id, bin) = try trash(file.url, hash)
                remember(Step(what: .file(whole), file: file.url, id: id, entry: entry, moved: bin))
                helper.touched(file.url)
                for shown in stores(of: file.url) { shown.workbench?.close(shown) }
            }
            leave(file.url, saying: String(format: t(whole.done), name), next)
        }
        Task { await refresh() }
        bench?.refreshWorkspace()
    }

    /// Only the file that was looked at: one that is another by the time it is in the Trash comes out again.
    private func trash(_ url: URL, _ hash: String) throws -> (step: Int, bin: URL) {
        guard try helper.now({ try await $0.isStill(url, hash) }) else { throw SeenHelper.Failure.wentOn }
        let bin = try toTrash(url)
        do {
            guard try helper.now({ try await $0.isStill(bin, hash) }) else { throw SeenHelper.Failure.wentOn }
            return (try helper.now { try await $0.removed(url, hash) }, bin)
        } catch {
            try FileManager.default.moveItem(at: bin, to: url)
            throw error
        }
    }

    // MARK: Taking it back

    /// Puts a step where it is taken back in its turn, by the toast or by ⌘Z.
    func remember(_ step: Step) {
        guard let manager = bench?.undoManager else { return }
        func register() { manager.registerUndo(withTarget: self) { changes in MainActor.assumeIsolated { changes.takeBack(step) } } }
        if manager.isUndoing || manager.isRedoing { register() } else {
            // A group of its own that ends here, not with the event: what else is done in the same moment is another step.
            let byEvent = manager.groupsByEvent
            manager.groupsByEvent = false
            manager.beginUndoGrouping()
            register()
            manager.endUndoGrouping()
            manager.groupsByEvent = byEvent
        }
        if typing == nil {
            typing = NotificationCenter.default.addObserver(forName: NSText.didChangeNotification, object: nil, queue: nil) { [weak self] note in
                MainActor.assumeIsolated {
                    // Something else was done last now: the way back of the step before it is ⌘Z.
                    guard let self, let said = self.said, (note.object as? NSView)?.window === self.bench?.window else { return }
                    self.bench?.dismiss(said)
                }
            }
        }
    }

    /// Says what was done, with the way back.
    func say(_ text: String) {
        said = bench?.notify(text, action: (t("Deshacer"), { [weak self] in self?.bench?.undoManager.undo() }))
    }

    /// Called while the undo manager undoes.
    private func takeBack(_ step: Step) {
        guard let bench else { return }
        if let said { bench.dismiss(said) }
        var place: Int?
        let done = attempt(step.file, else: { [weak self] in
            // It stays the last one, to be tried again. While this one is undone it would count as one to redo.
            DispatchQueue.main.async { self?.remember(step) }
        }) { folder in
            let id = step.id
            guard let file = step.file else { _ = try helper.now { try await $0.undo(id) }; return }
            switch step.what {
            case .seen: _ = try helper.now { try await $0.undo(id) }
            case .place, .file(.restore):
                if let store = stores(of: file).first { _ = try store.settled() }
                try keepVersion(of: file)
                let (undone, compared) = try helper.now { helper in
                    let undone = try await helper.undo(id)
                    guard let hash = undone.document?.baseline.hash else { return (undone, Compared?.none) }
                    return (undone, try await helper.compare(file, in: folder, hash: hash, text: nil))
                }
                show(undone.document, compared, of: file)
                if case .place(let change) = step.what { place = change.old.lowerBound }
            case .file(.recreate):
                if let store = stores(of: file).first { _ = try store.settled() }
                _ = try helper.now { try await $0.undo(id) }
                helper.touched(file)
                for store in stores(of: file) { store.showEarlier(store.source, of: file, gone: true) }
            case .file(.rename):
                guard let now = step.moved else { return }
                if let store = stores(of: now).first { _ = try store.settled() }
                _ = try helper.now { try await $0.undo(id) }
                follow(from: now, to: file)
            case .file(.remove):
                guard let bin = step.moved else { return }
                let parent = file.deletingLastPathComponent()
                try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
                try FileManager.default.moveItem(at: bin, to: file)
                do { _ = try helper.now { try await $0.undo(id) } } catch {
                    try FileManager.default.moveItem(at: file, to: bin)
                    throw error
                }
                helper.touched(file)
            }
        }
        if done {
            bench.undoManager.registerUndo(withTarget: self) { changes in MainActor.assumeIsolated { changes.doAgain(step) } }
            if let (file, at) = step.entry {
                files.removeAll { $0.path == file.path }
                files.insert(file, at: min(at, files.count))
                finished = false
            }
        }
        Task {
            if done, let entry = step.entry?.file { await open(entry, at: place) }
            await refresh()
            if done, step.entry == nil, let back = of(step.file) { await open(back) }
        }
        if case .file(let whole) = step.what, whole != .restore { bench.refreshWorkspace() }
    }

    /// ⇧⌘Z after a step was taken back.
    private func doAgain(_ step: Step) {
        switch step.what {
        case .seen(let looked):
            attempt(step.file) { _ in
                remember(Step(what: step.what, file: step.file, id: try helper.now { try await $0.see(looked) }, entry: step.entry))
                forget(Set(looked.map(\.path)))
            }
            Task { await refresh() }
        case .place(let change):
            // What was done after it is undone, so the text is the one the place was in.
            if let url = step.file, let store = stores(of: url).first { putBackNow(change, on: store, url); return }
            // Its tab was closed since.
            Task {
                guard let file = step.entry?.file else { return }
                await open(file)
                if let store = stores(of: file.url).first { putBack(change, on: store) }
            }
        case .file: if let file = step.entry?.file { putBack(of(file.url) ?? file) }
        }
    }

    // MARK: Around it

    /// Does something to a file, or says why not. Then all is as it was, but for what another program did: that is read.
    @discardableResult
    private func attempt(_ url: URL?, else failed: () -> Void = {}, _ work: (URL) throws -> Void) -> Bool {
        guard let bench, let folder = bench.workspace else { return false }
        do { try work(folder); return true } catch {
            let failure = error as? SeenHelper.Failure
            if failure?.code == "conflict" || failure?.code == "stale" {
                wentOn(url)
                return false
            }
            failed()
            // That it could not be saved was said by the document.
            if failure?.code != "unsaved" { bench.notify("\(t("No se ha cambiado nada")): \(reason(error, url))") }
            return false
        }
    }

    /// The file is another than the one on the screen: it is read again, and to be looked at again.
    private func wentOn(_ url: URL?) {
        bench?.notify(t("El archivo acaba de cambiar otra vez, así que no se ha tocado. Vuelve a mirarlo."))
        for store in url.map(stores) ?? [] { store.reloadIfChanged(); Task { await store.refreshLineChanges() } }
    }

    private func reason(_ error: Error, _ url: URL?) -> String {
        switch (error as? SeenHelper.Failure)?.code {
        case "permission-denied": return String(format: t("%@ no se puede escribir. Puede que sea de solo lectura o esté bloqueado."), url?.lastPathComponent ?? "")
        case "in-use": return String(format: t("Otro programa tiene %@ abierto y escribe en él. Vuelve a intentarlo cuando termine."), url?.lastPathComponent ?? "")
        case "already-exists": return t("Ya hay otro archivo con ese nombre.")
        case "unencodable": return t("El texto anterior tiene caracteres que no existen en la codificación del archivo.")
        default: break
        }
        switch (error as? CocoaError)?.code {
        case .featureUnsupported?: return t("Aquí no hay Papelera, así que el archivo se queda donde está.")
        case .fileNoSuchFile?, .fileReadNoSuchFile?: return t("El archivo ya no está en la Papelera.")
        case .fileWriteFileExists?: return t("Ya hay otro archivo con ese nombre.")
        default: return error.localizedDescription
        }
    }

    /// Every document of the app, also of a window that is just being made.
    private var everywhere: [ReaderStore] {
        let all = DocumentRouter.shared.all
        return all + (bench?.allStores.filter { own in !all.contains { $0 === own } } ?? [])
    }
    /// One with something typed in it comes first: that is what is on the screen.
    private func stores(of url: URL) -> [ReaderStore] {
        let all = everywhere.filter { $0.fileURL?.standardizedFileURL == url.standardizedFileURL }
        return all.filter(\.isDirty) + all.filter { !$0.isDirty }
    }

    private func listed(_ url: URL) -> (file: UnseenFile, at: Int)? {
        files.firstIndex { $0.path == url.standardizedFileURL.path }.map { (files[$0], $0) }
    }

    /// The text that is in the file until now, as restoring a version keeps it.
    private func keepVersion(of url: URL) throws {
        if let store = stores(of: url).first { try History.keep(store.source, of: url) }
        else if let text = FileTypes.decode(try Data(contentsOf: url))?.text { try History.keep(text, of: url) }
    }

    /// The documents that show the file go on with what the helper wrote.
    private func show(_ document: SeenHelper.Document?, _ compared: Compared?, of url: URL) {
        helper.touched(url)
        guard let document else { return }
        // What is typed in another one stays, as when any program writes the file.
        for store in stores(of: url) { if store.isDirty { store.reloadIfChanged() } else { store.take(document, compared) } }
    }

    private func follow(from: URL, to: URL) {
        helper.touched(from)
        helper.touched(to)
        for store in stores(of: from) { store.follow(to: to) }
    }

    /// They are off the list, and nothing is marked in them.
    func forget(_ paths: Set<String>) {
        files.removeAll { paths.contains($0.path) }
        finished = files.isEmpty
        for store in bench?.allStores ?? [] where Self.subject(of: store).map({ paths.contains($0.standardizedFileURL.path) }) == true { store.clearChanges() }
    }

    /// Nothing is left to look at in a file: on to the next.
    private func leave(_ url: URL, saying text: String, _ next: UnseenFile?) {
        forget([url.standardizedFileURL.path])
        say(text)
        if let next { Task { await open(next) } }
    }
}

private extension UnseenFile {
    /// With what is left to look at.
    func with(_ result: LineResult) -> UnseenFile { UnseenFile(path: path, state: state, from: from, count: result.rewritten ? nil : result.changes.count, why: why, hash: hash) }
}

extension String {
    /// As the helper compares it: with line feeds only, and without a byte order mark.
    var plain: String {
        let text = unicodeScalars.first == "\u{FEFF}" ? String(unicodeScalars.dropFirst()) : self
        return text.replacingOccurrences(of: "\r\n", with: "\n")
    }
}

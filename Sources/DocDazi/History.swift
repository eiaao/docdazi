import SwiftUI
import CryptoKit

/// Local version history: before a save replaces a file, the text on disk is kept as a snapshot,
/// at most every few minutes, the last 50 per file. Stored in Application Support, never synced.
/// Files that usually hold passwords or keys are left out, and what older releases kept of them is removed.
enum History {
    struct Version: Identifiable, Hashable {
        let url: URL
        let date: Date
        var id: URL { url }
    }

    private static let keep = 50
    /// Beside the versions, the path of the file they are of.
    private static let pathNote = "path.txt"
    private static let spacing: TimeInterval = 180

    private static var root: URL { AppData.folder.appendingPathComponent("History", isDirectory: true) }

    static func folder(for file: URL) -> URL {
        let digest = SHA256.hash(data: Data(file.standardizedFileURL.path.utf8)).prefix(10).map { String(format: "%02x", $0) }.joined()
        return root.appendingPathComponent(digest, isDirectory: true)
    }

    static func versions(of file: URL) -> [Version] {
        let folder = folder(for: file)
        let items = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        return items.filter { $0.pathExtension == "snapshot" }.compactMap { url in
            guard let date = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate else { return nil }
            return Version(url: url, date: date)
        }
        .sorted { $0.date > $1.date }
    }

    /// Keeps what is on disk now, before `newText` replaces it.
    static func snapshot(before newText: String, at file: URL) {
        guard let old = (try? Data(contentsOf: file)).flatMap(FileTypes.decode)?.text, old != newText, !old.isEmpty else { return }
        let existing = versions(of: file)
        if let latest = existing.first, Date().timeIntervalSince(latest.date) < spacing { return }
        if let latest = existing.first, let last = try? String(contentsOf: latest.url, encoding: .utf8), last == old { return }
        add(old, to: file)
        for version in existing.dropFirst(keep - 1) { try? FileManager.default.removeItem(at: version.url) }
    }

    /// Keeps `text` before something else takes its place, however short ago the last version was; not when that is the same.
    /// Throws when it cannot be kept: then nothing may take its place.
    static func keep(_ text: String, of file: URL) throws {
        let existing = versions(of: file)
        guard !text.isEmpty, existing.first.flatMap({ try? String(contentsOf: $0.url, encoding: .utf8) }) != text else { return }
        try write(text, to: file)
        for version in existing.dropFirst(keep - 1) { try? FileManager.default.removeItem(at: version.url) }
    }

    /// Adds `text` to the versions of `file`. Every version is written here.
    static func add(_ text: String, to file: URL) { try? write(text, to: file) }

    private static func write(_ text: String, to file: URL) throws {
        guard !isKeyFile(file) else { return }
        let folder = folder(for: file)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let time = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        // Several within a second are all kept.
        var name = time, number = 1
        while FileManager.default.fileExists(atPath: folder.appendingPathComponent(name + ".snapshot").path) { number += 1; name = "\(time)-\(number)" }
        try text.write(to: folder.appendingPathComponent(name + ".snapshot"), atomically: true, encoding: .utf8)
        try (file.path as NSString).write(to: folder.appendingPathComponent(pathNote), atomically: true, encoding: String.Encoding.utf8.rawValue)
    }

    // MARK: Files with passwords or keys

    /// Whether the name is one that files with passwords or keys go by. The Windows app has the same list.
    static func isKeyFile(_ file: URL) -> Bool {
        let name = file.lastPathComponent.lowercased()
        return [".env", "id_rsa", "id_dsa", "id_ecdsa", "id_ed25519"].contains(where: name.hasPrefix)
            || [".pem", ".key", ".ppk", ".p12", ".pfx", ".jks", ".keystore"].contains(where: name.hasSuffix)
            || [".npmrc", ".pypirc", ".netrc", "_netrc", ".pgpass", ".htpasswd"].contains(name)
            || ["credential", "secret"].contains(where: name.contains)
    }

    /// Versions that should be gone and are still there.
    struct Leftover {
        let folder: URL
        /// Nil when it is the note saying whose versions these are that could not be read, or the whole history.
        let file: URL?
        let error: Error
    }

    /// Removes the versions kept of `file` when it is a key file.
    static func removeKeyVersions(of file: URL) -> Leftover? {
        guard isKeyFile(file) else { return nil }
        let folder = folder(for: file)
        do { try remove(folder); return nil } catch { return Leftover(folder: folder, file: file, error: error) }
    }

    /// Removes the versions kept of every key file. Each folder has a note with its file's path;
    /// for one that lost it, `remembered` are the paths to try.
    static func removeAllKeyVersions(remembered: [URL]) -> [Leftover] {
        var leftovers = remembered.compactMap(removeKeyVersions)
        let folders: [URL]
        do {
            folders = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey])
        } catch where isMissing(error) {
            return leftovers
        } catch {
            return leftovers + [Leftover(folder: root, file: nil, error: error)]
        }
        let tried = Set(leftovers.map(\.folder.lastPathComponent))
        for folder in folders where !tried.contains(folder.lastPathComponent) {
            var file: URL?
            do {
                guard try folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else { continue }
                let owner = URL(fileURLWithPath: try String(contentsOf: folder.appendingPathComponent(pathNote), encoding: .utf8))
                file = owner
                if isKeyFile(owner) { try remove(folder) }
            } catch where isMissing(error) {
                continue // No note: whose versions these are is unknown, so they stay.
            } catch {
                leftovers.append(Leftover(folder: folder, file: file, error: error))
            }
        }
        return leftovers
    }

    /// The versions go first and the note last: after a failure the next launch still knows whose they are.
    private static func remove(_ folder: URL) throws {
        let items: [URL]
        do { items = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) }
        catch where isMissing(error) { return }
        var failure: Error?
        for item in items where item.lastPathComponent != pathNote {
            do { try FileManager.default.removeItem(at: item) }
            catch where isMissing(error) {} // The launch cleanup and an open tab may both be at it.
            catch { failure = error }
        }
        if let failure { throw failure }
        do { try FileManager.default.removeItem(at: folder) } catch where isMissing(error) {}
    }

    private static func isMissing(_ error: Error) -> Bool {
        let code = (error as? CocoaError)?.code
        return code == .fileNoSuchFile || code == .fileReadNoSuchFile
    }

    @MainActor private static var reported = Set<URL>()

    /// Tells the user about leftovers, each once per run: a save every second must not ask every second.
    @MainActor static func report(_ leftovers: [Leftover]) {
        let new = leftovers.filter { reported.insert($0.folder.standardizedFileURL).inserted }
        if !new.isEmpty { showLeftovers(new) }
    }

    @MainActor static var showLeftovers: ([Leftover]) -> Void = { leftovers in
        // Later, as this may come from a window being built.
        DispatchQueue.main.async {
            let prefs = AppPreferences.shared
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = prefs.t("No se pudieron borrar versiones anteriores que pueden contener contraseñas o claves")
            alert.informativeText = leftovers.map(describe).joined(separator: "\n\n")
            alert.runModal()
        }
    }

    static func describe(_ leftover: Leftover) -> String {
        [leftover.file?.path, leftover.folder.path, leftover.error.localizedDescription].compactMap { $0 }.joined(separator: "\n")
    }

    /// Line differences from `old` to `new`, in order, for a compact view.
    struct Line: Identifiable {
        enum Kind { case same, added, removed }
        let id: Int
        let kind: Kind
        let text: String
    }

    static func diff(from old: String, to new: String) -> [Line] {
        let a = old.components(separatedBy: "\n"), b = new.components(separatedBy: "\n")
        let changes = b.difference(from: a)
        var removed = Set<Int>(), inserted = Set<Int>()
        for change in changes {
            switch change {
            case .remove(let offset, _, _): removed.insert(offset)
            case .insert(let offset, _, _): inserted.insert(offset)
            }
        }
        var lines: [Line] = []
        var i = 0, j = 0
        while i < a.count || j < b.count {
            if i < a.count, removed.contains(i) {
                lines.append(Line(id: lines.count, kind: .removed, text: a[i])); i += 1
            } else if j < b.count, inserted.contains(j) {
                lines.append(Line(id: lines.count, kind: .added, text: b[j])); j += 1
            } else {
                if j < b.count { lines.append(Line(id: lines.count, kind: .same, text: b[j])) }
                i += 1; j += 1
            }
        }
        return lines
    }
}

/// File ▸ Version History: earlier saves of this file, what changed since each one, and a way back.
struct HistoryView: View {
    @ObservedObject var store: ReaderStore
    @State private var versions: [History.Version] = []
    @State private var selected: History.Version?
    @State private var text = ""
    @State private var onlyChanges = true
    @State private var leftover: History.Leftover?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(store.t("Historial de versiones")).font(.system(size: 14, weight: .semibold))
                Text(store.title).font(.system(size: 12)).foregroundStyle(.secondary)
                Spacer()
                Toggle(store.t("Solo cambios"), isOn: $onlyChanges).toggleStyle(.switch).controlSize(.small)
            }
            .padding(.horizontal, 16).frame(height: 44)
            Divider()
            if versions.isEmpty {
                Text(Self.emptyText(for: store.fileURL, leftover: leftover, t: store.t))
                    .font(.system(size: 12)).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity, maxHeight: .infinity).padding(30)
            } else {
                HStack(spacing: 0) {
                    List(versions, selection: $selected) { version in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(version.date.formatted(date: .abbreviated, time: .shortened)).font(.system(size: 12, weight: .medium))
                            Text(version.date.formatted(.relative(presentation: .named))).font(.system(size: 10.5)).foregroundStyle(.secondary)
                        }
                        .tag(version)
                    }
                    .listStyle(.sidebar)
                    .frame(width: 200)
                    Divider()
                    diffView
                }
            }
            Divider()
            HStack {
                Button(store.t("Cerrar")) { store.showHistory = false }.keyboardShortcut(.cancelAction)
                Spacer()
                Button(store.t("Restaurar esta versión")) { restore() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(selected == nil)
            }
            .padding(12)
        }
        .frame(width: 780, height: 520)
        .onAppear {
            if let file = store.fileURL {
                leftover = History.removeKeyVersions(of: file)
                if !History.isKeyFile(file) { versions = History.versions(of: file) }
            }
            selected = versions.first
        }
        .onChange(of: selected) { _, version in text = version.flatMap { try? String(contentsOf: $0.url, encoding: .utf8) } ?? "" }
    }

    /// What stands in for the list when there are no versions to show.
    static func emptyText(for file: URL?, leftover: History.Leftover?, t: (String) -> String) -> String {
        guard let file, History.isKeyFile(file) else {
            return t("Todavía no hay versiones anteriores. DocDazi guarda una antes de cada guardado, cada pocos minutos.")
        }
        let reason = t("Este archivo puede contener contraseñas o claves, así que DocDazi no guarda versiones anteriores.")
        guard let leftover else { return reason }
        return reason + "\n\n" + t("No se pudieron borrar versiones anteriores que pueden contener contraseñas o claves") + "\n" + History.describe(leftover)
    }

    private var diffView: some View {
        let lines = History.diff(from: text, to: store.markdownSource)
        let shown = onlyChanges ? lines.filter { $0.kind != .same } : lines
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if shown.isEmpty {
                    Text(store.t("Igual al documento actual.")).font(.system(size: 12)).foregroundStyle(.secondary).padding(16)
                }
                ForEach(shown) { line in
                    HStack(alignment: .top, spacing: 8) {
                        Text(line.kind == .added ? "+" : line.kind == .removed ? "−" : " ")
                            .foregroundStyle(line.kind == .added ? Color.green : line.kind == .removed ? Color.red : Color.secondary)
                        Text(line.text.isEmpty ? " " : line.text).textSelection(.enabled)
                    }
                    .font(.system(size: 11.5, design: .monospaced))
                    .padding(.horizontal, 12).padding(.vertical, 1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(line.kind == .added ? Color.green.opacity(0.1) : line.kind == .removed ? Color.red.opacity(0.1) : Color.clear)
                }
            }
            .padding(.vertical, 8)
        }
    }

    /// The current text is kept as a version first, so restoring can itself be undone.
    private func restore() {
        guard let file = store.fileURL, selected != nil else { return }
        History.add(store.markdownSource, to: file)
        store.restoreVersion(text)
        store.showHistory = false
    }
}

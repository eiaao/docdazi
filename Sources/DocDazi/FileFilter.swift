import Foundation

/// The types files are chosen by. Which files belong to one is known to the helper (desktop/src-tauri: file_types.json).
enum FileGroup: String, Codable, CaseIterable {
    case documents, tables, code, pictures, pdf, media

    var label: String {
        switch self {
        case .documents: return "Documentos"
        case .tables: return "Tablas"
        case .code: return "Código fuente"
        case .pictures: return "Imágenes"
        case .pdf: return "PDF"
        case .media: return "Audio y vídeo"
        }
    }
}

/// What of a folder is shown, as the helper is asked for it.
struct FileFilter: Codable, Equatable {
    /// Types and extensions add up; the rule and the hidden folders then narrow it.
    var types: [FileGroup] = []
    /// In lower case, without the dot.
    var extensions: [String] = []
    var rule = ""
    var regex = false
    /// Folders inside the working folder, without a final "/".
    var hidden: [String] = []

    var isOn: Bool { !types.isEmpty || !extensions.isEmpty || !trimmedRule.isEmpty || !hidden.isEmpty }
    private var trimmedRule: String { rule.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// "Documents, .json · !*.test.* · without docs/notes"
    func summary(_ t: (String) -> String) -> String {
        let kinds = (types.map { t($0.label) } + extensions.map { "." + $0 }).joined(separator: t(", "))
        let without = hidden.isEmpty ? "" : String(format: t("sin %@"), hidden.joined(separator: t(", ")))
        return [kinds, trimmedRule, without].filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

extension Array where Element: Equatable {
    /// Takes `element` out when it is in, and in when it is not.
    mutating func toggle(_ element: Element) {
        if let index = firstIndex(of: element) { remove(at: index) } else { append(element) }
    }
}

/// The filters the user saved, for every folder, and the one each folder uses.
@MainActor
final class FileFilters: ObservableObject {
    static let shared = FileFilters()

    struct Saved: Codable, Equatable, Identifiable {
        var name: String
        var filter: FileFilter
        var id: String { name }
    }

    struct Used: Codable, Equatable {
        var filter = FileFilter()
        /// That of the saved filter it is, until it is changed.
        var name: String?
    }

    private struct Kept: Codable {
        var saved: [Saved] = []
        /// By the path of the folder. Only those with a filter on.
        var used: [String: Used] = [:]
    }

    private static let key = "fileFilters"
    @Published private var kept: Kept {
        didSet {
            do { UserDefaults.standard.set(try JSONEncoder().encode(kept), forKey: Self.key) } catch { NSLog("DocDazi: filters: %@", "\(error)") }
        }
    }

    init() {
        guard let data = UserDefaults.standard.data(forKey: Self.key) else { kept = Kept(); return }
        do { kept = try JSONDecoder().decode(Kept.self, from: data) } catch {
            // Such as those of a later version: set aside, not lost.
            NSLog("DocDazi: filters: %@", "\(error)")
            UserDefaults.standard.set(data, forKey: Self.key + "Unread")
            kept = Kept()
        }
    }

    private func path(_ folder: URL) -> String { folder.standardizedFileURL.path }

    var saved: [Saved] { kept.saved }
    func used(in folder: URL) -> Used { kept.used[path(folder)] ?? Used() }

    /// Changes what the folder shows. What comes out of it is no saved filter any more.
    func change(in folder: URL, _ change: (inout FileFilter) -> Void) {
        var filter = used(in: folder).filter
        change(&filter)
        kept.used[path(folder)] = filter.isOn ? Used(filter: filter) : nil
    }

    func use(_ saved: Saved, in folder: URL) { kept.used[path(folder)] = Used(filter: saved.filter, name: saved.name) }
    func end(in folder: URL) { kept.used[path(folder)] = nil }

    static func name(_ typed: String) -> String { typed.trimmingCharacters(in: .whitespacesAndNewlines) }
    /// Another one is called so already.
    func isTaken(_ name: String, besides own: String?) -> Bool { name != own && kept.saved.contains { $0.name == name } }

    /// Saves a new filter, or `replacing` the one of that name, in every folder that uses it. It is used at once.
    func save(_ filter: FileFilter, as name: String, replacing old: String?, in folder: URL) {
        let saved = Saved(name: name, filter: filter)
        var next = kept
        if let index = next.saved.firstIndex(where: { $0.name == old }) { next.saved[index] = saved } else { next.saved.append(saved) }
        for (path, used) in next.used where old != nil && used.name == old { next.used[path] = Used(filter: filter, name: name) }
        next.used[path(folder)] = Used(filter: filter, name: name)
        kept = next
    }

    /// Folders that use it go on showing the same, without its name.
    func delete(_ name: String) {
        var next = kept
        next.saved.removeAll { $0.name == name }
        for (path, used) in next.used where used.name == name { next.used[path]?.name = nil }
        kept = next
    }

    #if DEBUG
    func clear() { kept = Kept() }
    #endif
}

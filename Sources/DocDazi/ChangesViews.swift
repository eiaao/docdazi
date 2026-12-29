import SwiftUI

/// The files other programs changed since the user looked at them. Not there while there are none.
struct ChangesSection: View {
    /// Past this many files they are listed by folder.
    private static let many = 200

    @ObservedObject var changes: Changes
    @ObservedObject var store: ReaderStore
    let palette: SidebarPalette
    let maxHeight: CGFloat
    @AppStorage("changesExpanded") private var expanded = true
    @State private var openFolders = Set<String>()

    var body: some View {
        if !changes.files.isEmpty {
            SidebarDisclosure(title: store.t("CAMBIOS"), icon: "plusminus", count: changes.files.count, palette: palette, maxHeight: maxHeight, expanded: $expanded) {
                if changes.switched || changes.files.count > Self.many {
                    HStack(spacing: 8) {
                        Text(store.t(changes.switched ? "Cambiaste de rama" : "Son muchos cambios")).foregroundStyle(palette.label)
                        Spacer(minLength: 0)
                        Button(store.t("Marcar todo como visto")) { Task { await changes.seeAll() } }.buttonStyle(.link)
                    }
                    .font(.system(size: 11.5)).padding(.horizontal, 8).padding(.vertical, 2)
                }
                if changes.files.count > Self.many { byFolder } else { ForEach(changes.files, id: \.path) { row($0) } }
            }
            .help(store.t("Archivos que cambiaron otros programas desde la última vez que los viste"))
            .contextMenu { Button(store.t("Marcar todo como visto")) { Task { await changes.seeAll() } } }
        } else if changes.finished {
            VStack(spacing: 0) {
                Divider()
                Label(store.t("Ya viste todos los cambios"), systemImage: "checkmark")
                    .font(.system(size: 11.5)).foregroundStyle(palette.label)
                    .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading).padding(.horizontal, 14)
            }
        }
    }

    private var byFolder: some View {
        let folders = Dictionary(grouping: changes.files) { folder(of: $0) }
        return ForEach(folders.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }, id: \.self) { folder in
            let files = folders[folder]!, open = openFolders.contains(folder)
            Button { if open { openFolders.remove(folder) } else { openFolders.insert(folder) } } label: {
                HStack(spacing: 8) {
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).rotationEffect(.degrees(open ? 90 : 0))
                    Text(folder.isEmpty ? "/" : folder).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 0)
                    Text(files.count == 1 ? store.t("1 archivo") : String(format: store.t("%d archivos"), files.count)).font(.system(size: 11)).foregroundStyle(palette.label)
                }
                .font(.system(size: 12.5)).padding(.horizontal, 8).padding(.vertical, 6).contentShape(Rectangle())
            }
            .buttonStyle(SidebarRowStyle(palette: palette))
            .help(folder)
            if open { LazyVStack(spacing: 2) { ForEach(files, id: \.path) { row($0, folderShown: true) } } }
        }
    }

    private func folder(of file: UnseenFile) -> String {
        let folder = file.url.deletingLastPathComponent().path, root = store.workspace?.standardizedFileURL.path ?? ""
        return folder.hasPrefix(root + "/") ? String(folder.dropFirst(root.count + 1)) : ""
    }

    private func row(_ file: UnseenFile, folderShown: Bool = false) -> some View {
        let name = file.url.lastPathComponent
        let selected = Changes.subject(of: store)?.standardizedFileURL.path == file.path
        // A name shared by two files also shows its folder.
        let shared = !folderShown && changes.files.filter { $0.url.lastPathComponent == name }.count > 1
        return Button { Task { await changes.open(file) } } label: {
            HStack(spacing: 8) {
                Image(systemName: (FileTypes.kind(of: file.url) ?? .text).symbol).font(.system(size: 12)).foregroundStyle(palette.label)
                Text(name).lineLimit(1)
                if shared { Text(file.url.deletingLastPathComponent().lastPathComponent).foregroundStyle(palette.faint).lineLimit(1) }
                Spacer(minLength: 0)
                Text(what(file)).font(.system(size: 11, weight: .medium)).foregroundStyle(palette.change(file.state)).fixedSize()
            }
            .font(.system(size: 12.5, weight: selected ? .medium : .regular))
            .padding(.horizontal, 8).padding(.vertical, 6).contentShape(Rectangle())
        }
        .buttonStyle(SidebarRowStyle(palette: palette, selected: selected, accent: store.accentColor))
        .contextMenu {
            if let whole = WholeFile(file.state, file.why) {
                Button(store.t(whole.label)) { changes.putBack(file) }
                Divider()
            }
            Button(store.t("Marcar todo como visto")) { Task { await changes.seeAll() } }
        }
        .help([file.path, file.from.map { "← " + $0 }, file.why.map { store.t($0.reason) }].compactMap { $0 }.joined(separator: "\n"))
    }

    private func what(_ file: UnseenFile) -> String {
        switch file.state {
        case .new: return store.t("Nuevo")
        case .deleted: return store.t("Eliminado")
        case .renamed: return store.t("Otro nombre")
        default: break
        }
        if file.why != nil { return store.t("Cambió") }
        switch file.count {
        case nil: return store.t("Reescrito")
        case 0?: return store.t("Espacios")
        case 1?: return store.t("1 cambio")
        case let count?: return String(format: store.t("%d cambios"), count)
        }
    }
}

extension SidebarPalette {
    func change(_ state: SeenState) -> Color {
        func rgb(_ value: UInt32) -> Color { Color(red: Double(value >> 16 & 0xFF) / 255, green: Double(value >> 8 & 0xFF) / 255, blue: Double(value & 0xFF) / 255) }
        switch state {
        case .new: return rgb(scheme == .dark ? 0x57C06C : 0x1F7A37)
        case .deleted: return Color(nsColor: MDColors.caution)
        default: return rgb(scheme == .dark ? 0x64B0FF : 0x0068D1)
        }
    }
}

extension Unshown {
    var reason: String {
        switch self {
        case .secret: return "Puede contener claves, así que no se guarda su texto"
        case .large: return "Ocupa más de 1 MB, así que no se guarda su texto"
        case .full: return "Las copias de esta carpeta ya ocupan 100 MB"
        case .binary: return "No es texto"
        case .unread: return "No se pudo leer"
        }
    }
}

/// Above the text while the file has changes that were not looked at.
struct ChangeBar: View {
    @ObservedObject var store: ReaderStore
    @ObservedObject var changes: Changes

    /// Places to go to one by one.
    private var count: Int { store.changesOffPage ? 0 : store.lineChanges?.changes.count ?? 0 }
    private var next: UnseenFile? { changes.beside(Changes.subject(of: store)) }

    var body: some View {
        if let result = store.lineChanges {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    text(result).lineLimit(1).fixedSize()
                    buttons(result, labels: true)
                }
                HStack(spacing: 6) {
                    text(result).lineLimit(1).frame(minWidth: 130, alignment: .leading)
                    buttons(result, labels: false)
                }
                VStack(alignment: .leading, spacing: 6) {
                    text(result)
                    HStack(spacing: 6) { buttons(result, labels: false) }
                }
                VStack(alignment: .leading, spacing: 6) {
                    text(result)
                    HStack(spacing: 6) { steps(result, labels: false) }
                    HStack(spacing: 6) { ends(result) }
                }
            }
            .buttonStyle(ChangeButtonStyle())
            .padding(.horizontal, 14).padding(.vertical, 6)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(store.t("Cambios"))
        }
    }

    private func text(_ result: LineResult) -> some View {
        let says = Self.says(result, at: store.changeAt, offPage: store.changesOffPage, store.t)
        return Text(says).font(.system(size: 11.5)).monospacedDigit().foregroundStyle(Color.primary.opacity(0.72)).help(says)
    }

    @ViewBuilder private func buttons(_ result: LineResult, labels: Bool) -> some View {
        steps(result, labels: labels)
        Spacer(minLength: 0)
        ends(result)
    }

    @ViewBuilder private func steps(_ result: LineResult, labels: Bool) -> some View {
        if count > 0 {
            button("chevron.up", store.t("Anterior"), labels, tip: store.t("Cambio anterior") + " · ⌃⌘↑") { await changes.step(-1) }
                .disabled((store.changeAt ?? 0) == 0 && next == nil)
        }
        // After the last place comes the next file.
        if let next, count == 0 || store.changeAt == count - 1 {
            Button { Task { await changes.step(1) } } label: {
                HStack(spacing: 4) {
                    if labels { Text(store.t("Siguiente archivo") + ":") }
                    Text(Self.short(next.url.lastPathComponent)).fontWeight(.medium)
                    Image(systemName: "chevron.right")
                }
                .fixedSize()
            }
            .tip("\(store.t("Siguiente archivo")): \(next.url.lastPathComponent) · ⌃⌘↓")
        } else if count > 0 {
            button("chevron.down", store.t("Siguiente"), labels, tip: store.t("Cambio siguiente") + " · ⌃⌘↓") { await changes.step(1) }
                .disabled(store.changeAt == count - 1)
        }
        if result.rewritten {
            Button(store.t("Ver el texto anterior")) { changes.showOld(of: store) }.fixedSize()
        } else if store.changesOffPage {
            Button(store.t("Ver el código fuente")) { store.showChangeInSource() }.fixedSize()
        } else if count > 0 {
            Button(store.t("Texto anterior")) { store.toggleOriginals() }.fixedSize()
                .buttonStyle(ChangeButtonStyle(active: store.showsOriginals ? store.accentColor : nil))
                .accessibilityAddTraits(store.showsOriginals ? .isSelected : [])
                .tip(store.t("Muestra u oculta el texto anterior de todos los cambios"))
        }
    }

    /// What is done with the file as a whole.
    @ViewBuilder private func ends(_ result: LineResult) -> some View {
        if let file = changes.of(Changes.subject(of: store)), let whole = WholeFile(result.state, result.why) {
            Button(store.t(whole.label)) { changes.putBack(file) }.fixedSize()
        }
        Button { Task { await changes.see(store) } } label: { Label(store.t("Visto"), systemImage: "checkmark").fixedSize() }
            .buttonStyle(ChangeButtonStyle(prominent: true))
            .tip(store.t("Quita el archivo de la lista. Si vuelve a cambiar, aparece otra vez") + " · ⌘D")
    }

    private func button(_ symbol: String, _ label: String, _ labels: Bool, tip: String, action: @escaping () async -> Void) -> some View {
        Button { Task { await action() } } label: {
            if labels { Label(label, systemImage: symbol).labelStyle(.titleAndIcon).fixedSize() } else { Image(systemName: symbol) }
        }
        .tip(tip).accessibilityLabel(tip)
    }

    private static func short(_ name: String) -> String { name.count > 28 ? name.prefix(16) + "…" + name.suffix(10) : name }

    static func says(_ result: LineResult, at place: Int?, offPage: Bool, _ t: (String) -> String) -> String {
        let count = result.changes.count
        switch result.state {
        case .new: return t("Archivo nuevo: todo es nuevo")
        case .renamed: return String(format: t("Cambió de nombre: antes era %@. El contenido es el mismo"), ((result.from ?? "") as NSString).lastPathComponent)
        case .deleted:
            guard let why = result.why else { return t("Este archivo se eliminó. Esto es lo que tenía") }
            return "\(t("Este archivo se eliminó")) · \(t(why.reason))"
        default: break
        }
        if let why = result.why { return "\(t("Cambió, pero no se puede ver qué tenía antes")) · \(t(why.reason))" }
        if result.rewritten { return t("Reescrito casi por completo") }
        if count == 0 { return t("Solo cambiaron espacios o líneas en blanco") }
        if offPage { return count == 1 ? t("1 cambio, que se ve en el código fuente") : String(format: t("%d cambios, que se ven en el código fuente"), count) }
        if let place { return String(format: t("Cambio %d de %d"), place + 1, count) }
        return count == 1 ? t("1 cambio desde la última vez que lo viste") : String(format: t("%d cambios desde la última vez que lo viste"), count)
    }
}

struct ChangeButtonStyle: ButtonStyle {
    var prominent = false
    /// The colour of one that is on.
    var active: Color?
    @Environment(\.isEnabled) private var enabled
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 11.5, weight: prominent ? .medium : .regular))
            .foregroundStyle(prominent ? Color.white : active ?? Color.primary.opacity(0.85))
            .padding(.horizontal, 9).frame(height: 24)
            .background(prominent ? Color(red: 0.04, green: 0.44, blue: 0.85) : Color.primary.opacity(hovering && enabled ? 0.1 : 0.05), in: RoundedRectangle(cornerRadius: 7))
            .opacity(!enabled ? 0.4 : configuration.isPressed ? 0.7 : 1)
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
    }
}

/// A table cell beside itself: what it was before when it changed, and the way to write about it.
struct CellWas: View {
    let was: String?
    let now: String
    let prefs: AppPreferences
    /// Nil for who does not work with an AI.
    var write: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let was {
                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 4) {
                    GridRow { label("Antes"); value(was) }
                    GridRow { label("Ahora"); value(now).fontWeight(.semibold) }
                }
            } else { value(now).fontWeight(.semibold) }
            if let write {
                Button(action: write) { Label(prefs.t("Escribir una nota"), systemImage: "text.bubble") }.buttonStyle(ChangeButtonStyle())
            }
        }
        .font(.system(size: 13))
        .padding(12)
        .frame(maxWidth: 360, maxHeight: 400)
        .fixedSize()
    }

    private func label(_ key: String) -> some View { Text(prefs.t(key)).foregroundStyle(.secondary) }
    private func value(_ text: String) -> Text { text.isEmpty ? Text(prefs.t("vacío")).foregroundStyle(.secondary) : Text(text) }
}

/// What the window says for a moment, such as that a file was seen, with a way to take it back.
struct NoticeView: View {
    @ObservedObject var bench: Workbench

    var body: some View {
        if let notice = bench.notice {
            HStack(spacing: 14) {
                Text(notice.text).fixedSize(horizontal: false, vertical: true)
                if let action = notice.action {
                    Button(action.label) { bench.dismiss(notice); action.run() }
                        .buttonStyle(.plain).fontWeight(.semibold).underline()
                }
            }
            .font(.system(size: 12.5)).foregroundStyle(.white)
            .padding(.horizontal, 16).padding(.vertical, 10)
            .background(Color(white: 0.16).opacity(0.96), in: RoundedRectangle(cornerRadius: 10))
            .shadow(color: .black.opacity(0.25), radius: 10, y: 3)
            .frame(maxWidth: 560)
            .padding(.bottom, 46).padding(.horizontal, 12)
            .transition(.opacity)
            .id(notice.id)
            .accessibilityAddTraits(.updatesFrequently)
        }
    }
}

/// In Settings: whether changes are followed, and what is kept for it.
struct ChangesSettings: View {
    @ObservedObject var prefs: AppPreferences
    /// What is kept to compare with, in bytes.
    @State private var kept: Int?
    @State private var asks = false
    @State private var failure: String?
    private func t(_ key: String) -> String { prefs.t(key) }

    var body: some View {
        Section {
            Toggle(t("Mostrar lo que cambian otros programas en la carpeta de trabajo"), isOn: Binding(get: { prefs.tracksChanges }, set: { track($0) }))
            Text(t("Para comparar se guarda en este equipo una copia de los archivos que has visto. De los que pueden contener claves solo se anota si cambiaron. Si lo apagas, no se guardan copias nuevas; las que ya hay se quedan en este equipo hasta que pulses «Borrar las copias». Al encenderlo se compara con ellas, y también aparece lo que hayas guardado aquí mientras tanto."))
                .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button(t("Borrar las copias")) { asks = true }.disabled((kept ?? 0) == 0)
                Spacer()
                if let failure { Text(failure).foregroundStyle(.red) }
                else if let kept { Text(Int64(kept), format: .byteCount(style: .file, spellsOutZero: false).locale(Locale(identifier: prefs.resolvedLanguage))).foregroundStyle(.secondary) }
            }
            .font(.system(size: 11.5))
        } header: { Text(t("Ver los cambios")) }
        .task { await perform {} }
        .confirmationDialog(t("¿Borrar las copias de lo que has visto?"), isPresented: $asks) {
            Button(t("Borrar las copias"), role: .destructive) { Task { await perform { try await SeenHelper.shared.clear() } } }
            Button(t("Cancelar"), role: .cancel) {}
        } message: {
            Text(t("Se borran las de todas las carpetas, y los cambios que no hayas visto dejan de mostrarse. Tus archivos no se tocan. Las carpetas abiertas empiezan de nuevo desde ahora."))
        }
    }

    private func track(_ on: Bool) {
        prefs.tracksChanges = on
        Task { await perform { try await SeenHelper.shared.track(on) } }
    }

    private func perform(_ change: () async throws -> Void) async {
        do {
            try await change()
            for bench in DocumentRouter.shared.workbenches { await bench.changes.forgotten() }
            kept = try await SeenHelper.shared.size()
            failure = nil
        } catch { failure = error.localizedDescription }
    }
}

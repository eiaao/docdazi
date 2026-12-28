import SwiftUI

/// The box above the tree that finds files by name and path, and what it has to say about it.
struct FileSearchBox: View {
    @ObservedObject var files: FilteredFiles
    let store: ReaderStore
    let palette: SidebarPalette
    @FocusState private var focused: Bool

    private var isWrong: Bool { files.isSearching && files.found.map { $0.hits == nil } == true }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(palette.label)
                TextField(files.regex ? "^docs/.*\\.md$" : store.t("Buscar archivos o rutas…"), text: $files.query)
                    .textFieldStyle(.plain).autocorrectionDisabled()
                    .focused($focused)
                    .accessibilityLabel(store.t("Buscar archivos o rutas…"))
                    .onSubmit { Task { await files.first()?.open(from: store) } }
                    .onExitCommand { files.query = "" }
                if !files.query.isEmpty {
                    Button { files.query = "" } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(palette.label)
                    }
                    .buttonStyle(.plain)
                    .help(store.t("Limpiar búsqueda"))
                    .accessibilityLabel(store.t("Limpiar búsqueda"))
                }
                RegexToggle(isOn: $files.regex, store: store, palette: palette) { focused = true }
            }
            .font(.system(size: 12.5))
            .padding(.leading, 9).padding(.trailing, 4).frame(height: 30)
            .sidebarCard(palette, radius: 8)
            .overlay { if isWrong { RoundedRectangle(cornerRadius: 8).stroke(palette.wrong, lineWidth: 1) } }
            if let note {
                Text(note).font(.system(size: 11)).foregroundStyle(isWrong ? palette.wrong : palette.label)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 9).padding(.top, 5)
            }
        }
        .padding(.horizontal, 12).padding(.top, 8)
    }

    private var note: String? {
        guard files.isSearching else { return nil }
        if let trouble = files.trouble { return String(format: store.t("La búsqueda no funciona: %@"), trouble) }
        guard let found = files.found else { return nil }
        guard let hits = found.hits else { return store.t("La expresión no está terminada o tiene un error.") }
        let count = String(format: store.t("Encontrados: %@"), files.number(hits.count))
        return found.filtered ? count + " " + store.t("(solo entre los archivos filtrados)") : count
    }
}

/// ".*", in the search box and beside a rule.
struct RegexToggle: View {
    @Binding var isOn: Bool
    let store: ReaderStore
    let palette: SidebarPalette
    var pressed: () -> Void = {}

    var body: some View {
        Button { isOn.toggle(); pressed() } label: {
            Text(verbatim: ".*").font(.system(size: 12, weight: isOn ? .bold : .regular, design: .monospaced))
                .foregroundStyle(isOn ? store.accentColor : palette.label)
                .frame(width: 26, height: 22)
                .background(isOn ? palette.active(store.accentColor) : .clear, in: RoundedRectangle(cornerRadius: 5))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .tip(store.t("Usar expresiones regulares"))
        .accessibilityLabel(store.t("Usar expresiones regulares"))
        .accessibilityAddTraits(isOn ? [.isToggle, .isSelected] : .isToggle)
    }
}

extension SidebarPalette {
    var wrong: Color { Color(nsColor: MDColors.caution) }
    var mark: Color { Color.yellow.opacity(scheme == .dark ? 0.35 : 0.45) }
}

extension FilteredFiles {
    /// "1,940", as the language of the app writes it.
    func number(_ count: Int) -> String { count.formatted(.number.locale(Locale(identifier: AppPreferences.shared.resolvedLanguage))) }
}

extension AttributedString {
    /// `parts`: start, length, start, length… in UTF-16 units.
    init(_ text: String, marking parts: [Int], _ color: Color) {
        self.init(text)
        for index in stride(from: 0, to: parts.count, by: 2) {
            guard let range = Range(NSRange(location: parts[index], length: parts[index + 1]), in: text).flatMap({ Range($0, in: self) }) else { continue }
            self[range].backgroundColor = color
        }
    }
}

/// Above the tree while a filter is on: which, and how many files it shows.
struct FilterBar: View {
    @ObservedObject var files: FilteredFiles
    @ObservedObject private var filters = FileFilters.shared
    let folder: URL
    let store: ReaderStore
    let palette: SidebarPalette

    var body: some View {
        let used = filters.used(in: folder)
        if used.filter.isOn {
            let name = used.name ?? used.filter.summary(store.t)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Group {
                    if let trouble = files.trouble {
                        Text(String(format: store.t("El filtro no funciona y se muestra todo: %@"), trouble)).foregroundStyle(palette.wrong)
                    } else {
                        // Together, so that in a narrow sidebar the numbers wrap below the name.
                        Text(String(format: store.t("Viendo: %@"), name)).fontWeight(.medium) + Text(count.map { " · " + $0 } ?? "").monospacedDigit()
                    }
                }
                .lineLimit(4).truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityLabel(String(format: store.t("Viendo: %@"), name) + (count.map { ", " + $0 } ?? ""))
                Button { filters.end(in: folder) } label: {
                    Image(systemName: "xmark").font(.system(size: 9.5, weight: .semibold)).frame(width: 20, height: 18).contentShape(Rectangle())
                }
                .buttonStyle(.plain).tip(store.t("Quitar el filtro")).accessibilityLabel(store.t("Quitar el filtro"))
            }
            .font(.system(size: 11.5)).foregroundStyle(store.accentColor)
            .padding(.leading, 9).padding(.trailing, 4).padding(.vertical, 5)
            .background(palette.active(store.accentColor), in: RoundedRectangle(cornerRadius: 8))
            .help(name)
            .padding(.bottom, 6)
        }
    }

    private var count: String? { files.shown.map { "\(files.number($0)) / \(files.number(files.total))" } }
}

/// The funnel's menu: the saved filters, types and extensions with how many files there are of each, the folders that
/// are not shown, and what is listed at all. The arrow keys go through it, Return or the space bar chooses.
struct FilterMenu: View {
    @ObservedObject var files: FilteredFiles
    @ObservedObject var bench: Workbench
    let folder: URL
    let store: ReaderStore
    @ObservedObject private var filters = FileFilters.shared
    @ObservedObject private var prefs = AppPreferences.shared
    @Environment(\.colorScheme) private var colorScheme
    @State private var showsExtensions = false
    @State private var cursor: Item?
    @FocusState private var focus: Field?

    enum Field: Hashable { case list, name, rule }

    enum Item: Hashable {
        case saved(String), edit(String), delete(String), new, keep
        case type(FileGroup), extensions, ending(String), hidden(String)
        case supported, all, hiddenFiles, ignored
        case regex, save, cancel
    }

    private var palette: SidebarPalette { SidebarPalette(scheme: colorScheme) }
    private var used: FileFilters.Used { filters.used(in: folder) }
    private func t(_ key: String) -> String { store.t(key) }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 1) {
                    if files.draft != nil { editor } else { list }
                }
                .padding(8)
            }
            .onChange(of: cursor) { _, item in if let item { proxy.scrollTo(item) } }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(width: 300).frame(maxHeight: 580)
        .fixedSize(horizontal: false, vertical: true)
        .font(.system(size: 12.5)).foregroundStyle(palette.text)
        // Beside the fields of a draft it would be one more stop for Tab.
        .focusable(files.draft == nil).focusEffectDisabled().focused($focus, equals: .list)
        .onAppear { focus = .list }
        .onChange(of: files.draft == nil) { _, closed in
            cursor = nil
            focus = closed ? .list : .name
        }
        .onKeyPress(keys: [.upArrow, .downArrow, .leftArrow, .rightArrow], action: move)
        .onKeyPress(.return) { choose() }
        .onKeyPress(.space) { focus == .list ? choose() : .ignored }
        // Between the two fields: by itself Tab comes back to the one it leaves. The arrows go to the rest.
        .onKeyPress(keys: [.tab]) { _ in
            guard files.draft != nil else { return .ignored }
            focus = focus == .name ? .rule : .name
            return .handled
        }
        .onKeyPress(.escape) {
            if files.draft != nil { files.draft = nil } else { files.isMenuOpen = false }
            return .handled
        }
    }

    // MARK: Keys

    /// Everything that can be chosen, as it lies on the screen.
    private var rows: [[Item]] {
        func pairs(_ items: [Item]) -> [[Item]] { stride(from: 0, to: items.count, by: 2).map { Array(items[$0..<min($0 + 2, items.count)]) } }
        if files.draft != nil { return pairs(FileGroup.allCases.map(Item.type)) + [[.regex], [.save, .cancel]] }
        var rows: [[Item]] = filters.saved.map { [.saved($0.name), .edit($0.name), .delete($0.name)] } + [[.new]]
        if canKeep { rows.append([.keep]) }
        rows += pairs(FileGroup.allCases.map(Item.type)) + [[.extensions]]
        if showsExtensions { rows += pairs(endings.map { .ending($0.name) }) }
        rows += used.filter.hidden.map { [.hidden($0)] } + [[.supported], [.all], [.hiddenFiles]]
        if bench.gitStatus?.canHideIgnored == true { rows.append([.ignored]) }
        return rows
    }

    private func move(_ press: KeyPress) -> KeyPress.Result {
        // In a text field left and right belong to the text.
        let sideways = press.key == .leftArrow || press.key == .rightArrow
        if sideways, focus != .list { return .ignored }
        let rows = rows
        guard let row = rows.firstIndex(where: { $0.contains { $0 == cursor } }), let column = rows[row].firstIndex(where: { $0 == cursor }) else {
            cursor = press.key == .upArrow ? rows.last?.first : rows.first?.first
            return .handled
        }
        if sideways {
            cursor = rows[row][min(max(column + (press.key == .leftArrow ? -1 : 1), 0), rows[row].count - 1)]
        } else {
            let next = rows[min(max(row + (press.key == .upArrow ? -1 : 1), 0), rows.count - 1)]
            cursor = next[min(column, next.count - 1)]
        }
        return .handled
    }

    private func choose() -> KeyPress.Result {
        if let cursor { choose(cursor) } else if files.draft != nil { save() } else { return .ignored }
        return .handled
    }

    private func choose(_ item: Item) {
        switch item {
        case .saved(let name):
            guard let saved = filters.saved.first(where: { $0.name == name }) else { return }
            if used.name == name { filters.end(in: folder) } else { filters.use(saved, in: folder) }
        case .edit(let name):
            guard let saved = filters.saved.first(where: { $0.name == name }) else { return }
            files.draft = .init(old: name, name: name, filter: saved.filter)
        case .delete(let name):
            cursor = nil
            filters.delete(name)
        case .new: files.draft = .init()
        case .keep: files.draft = .init(filter: used.filter)
        case .type(let type):
            if files.draft != nil { files.draft?.filter.types.toggle(type) } else { filters.change(in: folder) { $0.types.toggle(type) } }
        case .extensions: showsExtensions.toggle()
        case .ending(let name): filters.change(in: folder) { $0.extensions.toggle(name) }
        case .hidden(let path):
            cursor = nil
            filters.change(in: folder) { $0.hidden.toggle(path) }
        case .supported: prefs.workspaceFilter.allFiles = false
        case .all: prefs.workspaceFilter.allFiles = true
        case .hiddenFiles: prefs.workspaceFilter.showHidden.toggle()
        case .ignored: prefs.hidesIgnored.toggle()
        case .regex: files.draft?.filter.regex.toggle()
        case .save: save()
        case .cancel: files.draft = nil
        }
    }

    // MARK: The list

    /// A filter is on that is not saved under a name.
    private var canKeep: Bool { used.filter.isOn && used.name == nil }

    /// Those in the folder, and chosen ones it has no file of: they can be taken back.
    private var endings: [(name: String, count: Int)] {
        let found = files.counts?.extensions ?? []
        return found + used.filter.extensions.filter { name in !found.contains { $0.name == name } }.map { ($0, 0) }
    }

    @ViewBuilder private var list: some View {
        if let trouble = files.trouble {
            Text(String(format: t("No se puede filtrar ahora: %@"), trouble))
                .font(.system(size: 11.5)).foregroundStyle(palette.wrong).fixedSize(horizontal: false, vertical: true).padding(8)
        }
        title("Mis filtros")
        ForEach(filters.saved) { saved in
            HStack(spacing: 0) {
                row(.saved(saved.name), saved.name, count: files.count(of: saved), isOn: used.name == saved.name)
                icon(.edit(saved.name), "pencil", String(format: t("Cambiar “%@”"), saved.name))
                icon(.delete(saved.name), "xmark", String(format: t("Eliminar “%@”"), saved.name))
            }
        }
        row(.new, t("Nuevo filtro…"), symbol: "plus")
        if canKeep { row(.keep, t("Guardar el filtro actual…"), symbol: "square.and.arrow.down") }
        title("Por tipo")
        grid(FileGroup.allCases) { type in
            row(.type(type), t(type.label), count: files.counts?.types[type], isOn: used.filter.types.contains(type))
        }
        let chosen = used.filter.extensions.count
        row(.extensions, t("Por extensión"), symbol: showsExtensions ? "chevron.down" : "chevron.right",
            detail: chosen == 0 ? nil : String(format: t("Elegidas: %d"), chosen))
        if showsExtensions {
            grid(endings.map(\.name)) { name in
                row(.ending(name), "." + name, count: endings.first { $0.name == name }?.count, isOn: used.filter.extensions.contains(name))
            }
        }
        if !used.filter.hidden.isEmpty {
            title("Carpetas que no se muestran")
            ForEach(used.filter.hidden, id: \.self) { path in
                row(.hidden(path), path, isOn: true, detail: t("Volver a mostrar"))
            }
        }
        Divider().padding(.vertical, 6).padding(.horizontal, 6)
        row(.supported, t("Archivos compatibles"), isOn: !prefs.workspaceFilter.allFiles)
        row(.all, t("Todos los archivos"), isOn: prefs.workspaceFilter.allFiles)
        Divider().padding(.vertical, 6).padding(.horizontal, 6)
        row(.hiddenFiles, t("Mostrar archivos ocultos"), isOn: prefs.workspaceFilter.showHidden)
        row(.ignored, t("Ocultar archivos ignorados por Git"), isOn: prefs.hidesIgnored)
            .disabled(bench.gitStatus?.canHideIgnored != true)
    }

    // MARK: A filter that is written

    /// A field that goes away writes what it held once more: that does not open the draft again.
    private var draft: Binding<FilteredFiles.Draft> { Binding(get: { files.draft ?? .init() }, set: { if files.draft != nil { files.draft = $0 } }) }
    private var draftName: String { FileFilters.name(draft.wrappedValue.name) }
    private var isTaken: Bool { filters.isTaken(draftName, besides: draft.wrappedValue.old) }
    private var canSave: Bool { if case .files = files.draftFits { return !draftName.isEmpty && !isTaken } else { return false } }

    private func save() {
        guard canSave, let draft = files.draft else { return }
        filters.save(draft.filter, as: draftName, replacing: draft.old, in: folder)
        files.draft = nil
    }

    @ViewBuilder private var editor: some View {
        let filter = draft.wrappedValue.filter
        title(draft.wrappedValue.old == nil ? "Nuevo filtro" : "Cambiar el filtro")
        field(isWrong: isTaken) {
            TextField(t("Nombre, por ejemplo: Solo documentos"), text: draft.name)
                .focused($focus, equals: .name).accessibilityLabel(t("Nombre del filtro"))
        }
        if isTaken { note(t("Ya hay un filtro con ese nombre."), isWrong: true) }
        title("Tipo (ninguno: todos)")
        grid(FileGroup.allCases) { type in row(.type(type), t(type.label), isOn: filter.types.contains(type)) }
        if !filter.extensions.isEmpty { chosen(filter.extensions.map { ("." + $0, $0) }) { files.draft?.filter.extensions.toggle($0) } }
        if !filter.hidden.isEmpty {
            title("Carpetas que no se muestran")
            chosen(filter.hidden.map { ($0, $0) }) { files.draft?.filter.hidden.toggle($0) }
        }
        title("Regla (opcional)")
        field(isWrong: files.draftFits == .wrong) {
            TextField(filter.regex ? "^docs/.*\\.md$" : "*.md, docs/**, !*.test.*", text: draft.filter.rule)
                .autocorrectionDisabled().focused($focus, equals: .rule).accessibilityLabel(t("Regla"))
            RegexToggle(isOn: draft.filter.regex, store: store, palette: palette)
                .background { ring(.regex) }.id(Item.regex)
        }
        note(filter.regex ? t("Se compara con la ruta completa, sin distinguir mayúsculas.")
                          : t("Separa con comas; ! al principio excluye. * es cualquier texto y docs/** una carpeta entera."))
        switch files.draftFits {
        case .unknown: note(files.trouble ?? " ", isWrong: files.trouble != nil)
        case .wrong: note(t("La expresión no está terminada o tiene un error."), isWrong: true)
        case .files(let count): note(String(format: t("Coinciden %@ de %@ archivos"), files.number(count), files.number(files.total)))
        }
        HStack(spacing: 6) {
            Button(t("Guardar y usar")) { save() }.buttonStyle(ChangeButtonStyle(prominent: true)).disabled(!canSave)
                .background { ring(.save) }.id(Item.save)
            Button(t("Cancelar")) { files.draft = nil }.buttonStyle(ChangeButtonStyle())
                .background { ring(.cancel) }.id(Item.cancel)
        }
        .padding(8)
    }

    /// What else the filter has, each to be taken out.
    private func chosen(_ items: [(label: String, value: String)], _ remove: @escaping (String) -> Void) -> some View {
        ForEach(items, id: \.value) { item in
            Button { remove(item.value) } label: {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark").font(.system(size: 10, weight: .semibold)).foregroundStyle(store.accentColor).frame(width: 14)
                    Text(item.label).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 8).frame(height: 26).contentShape(Rectangle())
            }
            .buttonStyle(SidebarRowStyle(palette: palette)).accessibilityAddTraits(.isSelected)
        }
    }

    // MARK: Pieces

    private func title(_ key: String) -> some View {
        Text(t(key)).font(.system(size: 11, weight: .semibold)).foregroundStyle(palette.label)
            .padding(.horizontal, 8).padding(.top, 8).padding(.bottom, 3).accessibilityAddTraits(.isHeader)
    }

    private func note(_ text: String, isWrong: Bool = false) -> some View {
        Text(text).font(.system(size: 11)).foregroundStyle(isWrong ? palette.wrong : palette.label)
            .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 8).padding(.top, 4)
    }

    private func field(isWrong: Bool, @ViewBuilder _ content: () -> some View) -> some View {
        HStack(spacing: 4, content: content)
            .textFieldStyle(.plain)
            .padding(.leading, 8).padding(.trailing, 4).frame(height: 28)
            .background(palette.hover, in: RoundedRectangle(cornerRadius: 7))
            .overlay { RoundedRectangle(cornerRadius: 7).stroke(isWrong ? palette.wrong : palette.cardBorder, lineWidth: 1) }
            .padding(.horizontal, 8)
    }

    private func grid<Element: Hashable>(_ elements: [Element], @ViewBuilder _ cell: @escaping (Element) -> some View) -> some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 0), GridItem(.flexible(), spacing: 0)], spacing: 1) {
            ForEach(elements, id: \.self) { cell($0) }
        }
    }

    private func ring(_ item: Item) -> some View {
        RoundedRectangle(cornerRadius: 7).stroke(cursor == item ? store.accentColor : .clear, lineWidth: 2)
    }

    private func icon(_ item: Item, _ symbol: String, _ label: String) -> some View {
        Button { choose(item) } label: { Image(systemName: symbol).font(.system(size: 10.5)).frame(width: 26, height: 26).contentShape(Rectangle()) }
            .buttonStyle(SidebarRowStyle(palette: palette)).background { ring(item) }
            .tip(label).accessibilityLabel(label).id(item)
    }

    /// `isOn` nil: it does something instead of being on or off.
    private func row(_ item: Item, _ label: String, symbol: String? = nil, count: Int? = nil, isOn: Bool? = nil, detail: String? = nil) -> some View {
        Button { choose(item) } label: {
            HStack(spacing: 6) {
                Image(systemName: symbol ?? "checkmark").font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(isOn == nil ? palette.label : store.accentColor)
                    .opacity(isOn == false ? 0 : 1).frame(width: 14)
                Text(label).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 2)
                if let detail = detail ?? count.map(files.number) {
                    Text(detail).font(.system(size: 11)).monospacedDigit().foregroundStyle(palette.label).fixedSize()
                }
            }
            .padding(.horizontal, 8).frame(height: 26).contentShape(Rectangle())
        }
        .buttonStyle(SidebarRowStyle(palette: palette)).background { ring(item) }
        .accessibilityAddTraits(isOn == nil ? [] : isOn! ? [.isToggle, .isSelected] : .isToggle)
        .help(label).id(item)
    }
}

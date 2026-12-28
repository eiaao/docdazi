import AppKit
import Combine
import PDFKit
import SwiftUI

/// Git's history: the commits of a branch at the left, what one of them did to a file at the right.
struct GitHistoryView: View {
    @ObservedObject var store: ReaderStore
    @ObservedObject var history: GitHistory
    @ObservedObject private var prefs = AppPreferences.shared
    @Environment(\.colorScheme) private var colorScheme
    @FocusState private var isSearching: Bool
    @State private var picks: Pick?

    private enum Pick: Identifiable {
        case branch, from, to
        var id: Self { self }
    }

    /// Below this the page goes under the list.
    static let narrow: CGFloat = 560

    private var palette: SidebarPalette { SidebarPalette(scheme: colorScheme) }
    private func t(_ key: String) -> String { prefs.t(key) }

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let layout = size.width < Self.narrow ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
            layout {
                list
                    .frame(width: size.width < Self.narrow ? size.width : max(230, min(420, size.width * 0.36)), height: size.width < Self.narrow ? size.height * 0.46 : size.height)
                    .background { LinearGradient(colors: [palette.top, palette.bottom], startPoint: .top, endPoint: .bottom) }
                    .overlay(alignment: size.width < Self.narrow ? .bottom : .trailing) {
                        Rectangle().fill(palette.rail).frame(width: size.width < Self.narrow ? nil : 1, height: size.width < Self.narrow ? 1 : nil)
                    }
                page.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background { HistoryKeys(history: history, store: store) }
        .onAppear { history.appeared() }
        .onDisappear { history.disappeared() }
        .onChange(of: history.query == nil) { _, closed in if !closed { isSearching = true } }
    }

    // MARK: The list

    private var list: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let comparison = history.comparison { compared(comparison) } else { commits }
            if let trouble = history.trouble { says(trouble) }
            else if history.isLoaded, history.repository?.head == nil, history.branch == nil { says(t("Todavía no hay ningún commit.")) }
            else if history.isEmpty, history.comparison == nil { says(t("No coincide ningún commit.")) }
            else if history.comparison != nil, history.files?.isEmpty == true { says(t("No hay diferencias.")) }
            else {
                GitHistoryList(history: history, prefs: prefs, scheme: colorScheme)
                    .id(ObjectIdentifier(history))
            }
        }
    }

    private func says(_ text: String) -> some View {
        Text(text).font(.system(size: 13)).foregroundStyle(palette.label).multilineTextAlignment(.center)
            .padding(.horizontal, 20).padding(.vertical, 40)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    @ViewBuilder private var commits: some View {
        HStack(spacing: 2) {
            if history.repository != nil {
                Button { picks = .branch } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.triangle.branch").font(.system(size: 12))
                        Text(history.name).fontWeight(.semibold).lineLimit(1).truncationMode(.middle)
                        Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                    }
                    .padding(.horizontal, 9).frame(height: 30).contentShape(Rectangle())
                }
                .buttonStyle(SidebarRowStyle(palette: palette))
                .tip(t("Ver otra rama")).accessibilityLabel("\(t("Ver otra rama")): \(history.name)")
                .popover(isPresented: picking(.branch), arrowEdge: .bottom) {
                    BranchChoice(history: history, title: nil, current: history.name, first: history.repository?.branch == nil ? [history.t("HEAD")] : []) { picks = nil; history.look(at: $0 == history.t("HEAD") ? nil : $0) }
                }
            }
            Spacer(minLength: 0)
            if history.repository?.head != nil {
                icon("magnifyingglass", t("Buscar commits"), isOn: history.query != nil) { history.query = history.query == nil ? "" : nil }
                icon("arrow.left.arrow.right", t("Comparar dos versiones")) { history.compareBranches() }
            }
        }
        .font(.system(size: 13))
        .padding(.leading, 10).padding(.trailing, 8).frame(height: 48)
        if history.query != nil {
            TextField(t("Buscar en mensajes o autores"), text: Binding(get: { history.query ?? "" }, set: { if history.query != nil { history.query = $0 } }))
                .textFieldStyle(.plain).autocorrectionDisabled().font(.system(size: 13))
                .focused($isSearching)
                .onSubmit { history.focusList() }
                .padding(.horizontal, 10).frame(height: 30)
                .sidebarCard(palette, radius: 8)
                .accessibilityLabel(t("Buscar en mensajes o autores"))
                .padding(.horizontal, 10).padding(.bottom, 8)
        }
        if let file = history.only {
            HStack(spacing: 6) {
                Text(String(format: t("Historial de %@"), (file as NSString).lastPathComponent)).lineLimit(1).truncationMode(.middle).help(file)
                Spacer(minLength: 0)
                Button { history.showHistory(of: nil) } label: {
                    Image(systemName: "xmark").font(.system(size: 9.5, weight: .semibold)).frame(width: 22, height: 22).contentShape(Rectangle())
                }
                .buttonStyle(.plain).tip(t("Ver todos los commits")).accessibilityLabel(t("Ver todos los commits"))
            }
            .font(.system(size: 12)).foregroundStyle(store.accentColor)
            .padding(.leading, 10).padding(.trailing, 5).padding(.vertical, 4)
            .background(palette.active(store.accentColor), in: RoundedRectangle(cornerRadius: 8))
            .padding(.horizontal, 10).padding(.bottom, 8)
        }
    }

    private func picking(_ pick: Pick) -> Binding<Bool> { Binding(get: { picks == pick }, set: { if !$0, picks == pick { picks = nil } }) }

    private func icon(_ symbol: String, _ label: String, isOn: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 12.5)).foregroundStyle(isOn ? store.accentColor : palette.label)
                .frame(width: 30, height: 30)
                .background(isOn ? palette.active(store.accentColor) : .clear, in: RoundedRectangle(cornerRadius: 8))
                .contentShape(Rectangle())
        }
        .buttonStyle(SidebarRowStyle(palette: palette)).tip(label).accessibilityLabel(label)
    }

    // MARK: Two compared

    @ViewBuilder private func compared(_ comparison: GitHistory.Comparison) -> some View {
        HStack(spacing: 2) {
            icon("chevron.left", t("Volver")) { history.back() }
            Text(t("Comparar versiones")).fontWeight(.semibold)
            Spacer(minLength: 0)
        }
        .font(.system(size: 13)).padding(.horizontal, 10).frame(height: 48)
        VStack(spacing: 6) {
            side(.from, "Desde", comparison.from)
            side(.to, "Hasta", comparison.to)
        }
        .padding(.horizontal, 10).padding(.bottom, 8)
        if history.isApart { sentence(t("Las dos ramas no tienen un comienzo común. Se ve todo lo que las distingue.")) }
        else if comparison.isOfBranches {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                sentence(comparison.all ? t("Todas las diferencias") : String(format: t("Solo lo que cambió %@"), history.label(comparison.to)))
                Button(t(comparison.all ? "Ver solo lo que cambió" : "Ver todas las diferencias")) {
                    var other = comparison
                    other.all.toggle()
                    history.compare(other)
                }
                .buttonStyle(.plain).foregroundStyle(store.accentColor).fixedSize()
                Spacer(minLength: 0)
            }
            .font(.system(size: 11)).padding(.trailing, 10)
        }
    }

    private func sentence(_ text: String) -> some View {
        Text(text).font(.system(size: 11)).foregroundStyle(palette.label).lineLimit(3).padding(.leading, 14).padding(.bottom, 6)
    }

    private func side(_ pick: Pick, _ label: String, _ side: GitHistory.Side) -> some View {
        let name = history.label(side)
        return Button { picks = pick } label: {
            HStack(spacing: 6) {
                Text(t(label)).font(.system(size: 11.5)).foregroundStyle(palette.label)
                Text(name).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(palette.label)
            }
            .font(.system(size: 13)).padding(.horizontal, 10).frame(height: 30).contentShape(Rectangle())
        }
        .buttonStyle(.plain).sidebarCard(palette, radius: 8)
        .accessibilityLabel("\(t(label)): \(name)")
        .popover(isPresented: picking(pick), arrowEdge: .bottom) {
            let present = history.t("Los archivos de ahora")
            BranchChoice(history: history, title: t(label), current: name, first: pick == .to ? [present] : []) { name in
                picks = nil
                guard var other = history.comparison else { return }
                let side = name == present && pick == .to ? GitHistory.Side.present : .branch(name)
                if pick == .from { other.from = side } else { other.to = side }
                other.all = false
                history.compare(other)
            }
        }
    }

    // MARK: The page

    @ViewBuilder private var page: some View {
        if let shown = history.shown {
            VStack(spacing: 0) {
                HStack(spacing: 4) {
                    Text(shown.file.name).font(.system(size: 13, weight: .semibold)).lineLimit(1).truncationMode(.middle).help(shown.file.path)
                    Spacer(minLength: 4)
                    if shown.isLaidOut {
                        Button { history.bySource.toggle() } label: {
                            Text(t("Código")).font(.system(size: 12.5)).foregroundStyle(history.bySource ? store.accentColor : palette.label)
                                .padding(.horizontal, 10).frame(height: 28)
                                .background(history.bySource ? palette.active(store.accentColor) : .clear, in: RoundedRectangle(cornerRadius: 7))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(SidebarRowStyle(palette: palette))
                        .tip(t("Comparar línea por línea"))
                        .accessibilityAddTraits(history.bySource ? [.isToggle, .isSelected] : .isToggle)
                    }
                    if case .text = shown.content {
                        icon("arrow.up", t("Cambio anterior") + " · ⇧F8") { history.page.step(-1) }
                        icon("arrow.down", t("Cambio siguiente") + " · F8") { history.page.step(1) }
                    }
                }
                .padding(.leading, 22).padding(.trailing, 10).frame(height: 48)
                .overlay(alignment: .bottom) { Rectangle().fill(palette.rail).frame(height: 1) }
                switch shown.content {
                case .says(let text): says(text)
                case .picture(_, let text), .pdf(_, let text):
                    Text(text).font(.system(size: 12)).foregroundStyle(palette.label).padding(.top, 14).padding(.bottom, 6)
                    HistoryPageView(history: history, store: store, prefs: prefs)
                case .text: HistoryPageView(history: history, store: store, prefs: prefs)
                }
            }
        } else if history.isLoaded, history.trouble == nil, history.files?.isEmpty == true, history.comparison == nil {
            says(t(history.isCut ? "Este repositorio no tiene lo que había antes de este commit, así que no se sabe qué cambió." : "No hay diferencias."))
        } else { Color.clear }
    }
}

/// Where the text of a commit is drawn, or a picture.
private struct HistoryPageView: NSViewRepresentable {
    @ObservedObject var history: GitHistory
    @ObservedObject var store: ReaderStore
    @ObservedObject var prefs: AppPreferences

    func makeNSView(context: Context) -> NSView {
        let view = history.page.container
        view.removeFromSuperview()
        return view
    }
    func updateNSView(_ view: NSView, context: Context) { history.page.sync(isDark: store.isDark) }
}

/// The page of the file that is shown, with what stood there before. The places that changed are gone to one by one.
@MainActor
final class HistoryPage: NSObject {
    unowned let history: GitHistory
    let container = ViewerContainer()
    let text = MDTextView.make()
    private let scroll = NSScrollView()
    private var drawn: Key?
    private var path: String?
    private(set) var places: [NSRange] = []
    private(set) var at: Int?
    private var redraws: AnyCancellable?
    private var isDark = false

    private struct Key: Equatable { let version: Int, bySource: Bool, size: Double, accent: String, language: String, isDark: Bool }

    init(_ history: GitHistory) {
        self.history = history
        super.init()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.drawsBackground = false
        scroll.automaticallyAdjustsContentInsets = false
        scroll.findBarPosition = .belowContent
        scroll.documentView = text
        text.isEditable = false
        text.isSelectable = true
        text.minimumInset = 30
        text.verticalInset = 18
        text.mdLayoutManager?.showsCopyButton = false
        text.localize = { history.t($0) }
        // Formulas and diagrams are there a moment later.
        redraws = NotificationCenter.default.publisher(for: .mermaidDidRender).sink { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, case .text(let old, let new, _, .markdown)? = history.shown?.content, !history.bySource,
                      [old, new].contains(where: { $0?.contains("mermaid") == true || $0?.contains("$") == true || $0?.contains("```math") == true }) else { return }
                self.drawn = nil
                self.sync(isDark: self.isDark)
            }
        }
    }

    func sync(isDark: Bool) {
        self.isDark = isDark
        let prefs = AppPreferences.shared
        text.columnWidth = prefs.columnWidth
        text.updateInsets()
        text.mdLayoutManager?.accent = prefs.accentNSColor
        let key = Key(version: history.version, bySource: history.bySource, size: prefs.fontSize, accent: prefs.accent, language: prefs.resolvedLanguage, isDark: isDark)
        guard let shown = history.shown, key != drawn else { return }
        // The same file as before, somewhat changed or drawn in another way: it is read on from there.
        let stays = path == shown.file.path && drawn?.bySource == key.bySource && (drawn == nil || drawn?.version == key.version || history.isPresent)
        drawn = key
        path = shown.file.path
        switch shown.content {
        case .says: break
        case .picture(let image, _): container.show(PictureView(image))
        case .pdf(let data, _):
            let view = PDFView()
            view.backgroundColor = .clear
            view.document = PDFDocument(data: data)
            view.autoScales = true
            container.show(view)
        case .text(let old, let new, let changes, let kind):
            let renderer = MarkdownRenderer(size: prefs.fontSize, accent: prefs.accentNSColor, language: prefs.resolvedLanguage)
            renderer.dark = isDark
            renderer.maxImageWidth = min(prefs.columnWidth, 1200)
            renderer.mermaid = { MermaidRenderer.shared.result(for: $0, dark: isDark) }
            renderer.math = { MathRenderer.shared.result(for: $0, display: $1, dark: isDark, size: prefs.fontSize) }
            show(ComparedPage(old: old, new: new, changes: changes, kind: kind, bySource: history.bySource, renderer: renderer), stays: stays)
        }
    }

    private func show(_ page: ComparedPage, stays: Bool) {
        if scroll.superview !== container { container.show(scroll) }
        let origin = scroll.contentView.bounds.origin
        places = page.places
        if !stays || at.map({ $0 >= places.count }) == true { at = nil }
        guard let storage = text.textStorage else { return }
        storage.beginEditing()
        storage.deleteCharacters(in: NSRange(location: 0, length: storage.length))
        storage.append(page.text)
        storage.endEditing()
        text.bands = page.bands
        text.here = at.map { places[$0] }
        text.setSelectedRange(NSRange(location: 0, length: 0))
        scroll.contentView.scroll(to: stays ? origin : .zero)
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    /// To the next place, or the one before; around the end.
    func step(_ by: Int) {
        guard !places.isEmpty else { return }
        let to = at.map { ($0 + by + places.count) % places.count } ?? (by > 0 ? 0 : places.count - 1)
        at = to
        let place = places[to]
        text.here = place
        let area = text.area(of: NSRange(location: place.location, length: min(place.length, 5_000))), view = text.visibleRect
        guard area.minY < view.minY + 20 || area.maxY > view.maxY - 20 else { return }
        text.scrollCharacterToTop(place.location, offset: max(20, min(150, (view.height - area.height) / 2)))
    }

    func find(_ action: NSTextFinder.Action) {
        container.window?.makeFirstResponder(text)
        let item = NSMenuItem()
        item.tag = action.rawValue
        text.performFindPanelAction(item)
    }
}

/// F8 and Esc, wherever the focus is in the tab.
private struct HistoryKeys: NSViewRepresentable {
    let history: GitHistory
    let store: ReaderStore

    func makeNSView(context: Context) -> Watcher { Watcher() }
    func updateNSView(_ view: Watcher, context: Context) { view.history = history; view.store = store }

    final class Watcher: NSView {
        weak var history: GitHistory?
        weak var store: ReaderStore?
        private var monitor: Any?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, let window, event.window === window, window.attachedSheet == nil, store?.workbench?.focusedStore === store else { return event }
                return history?.pressed(event, in: window) == true ? nil : event
            }
        }
        deinit { if let monitor { NSEvent.removeMonitor(monitor) } }
    }
}

extension GitHistory {
    /// F8 and Esc. False when the key is somebody else's.
    func pressed(_ event: NSEvent, in window: NSWindow) -> Bool {
        let held = event.modifierFlags.intersection([.command, .option, .control, .shift]), editor = window.firstResponder as? NSTextView
        // A word is being put together.
        if editor?.hasMarkedText() == true { return false }
        if event.specialKey == .f8, held.isSubset(of: .shift) {
            page.step(held.isEmpty ? 1 : -1)
            return true
        }
        // The find bar of the page closes first.
        guard event.keyCode == 53, held.isEmpty, page.text.enclosingScrollView?.isFindBarVisible != true else { return false }
        guard back() else { return false }
        focusList()
        return true
    }

    var accent: NSColor { AppPreferences.shared.accentNSColor }

    /// So that the arrow keys go through the commits.
    func focusList() {
        DispatchQueue.main.async { [weak self] in
            guard let window = self?.bench?.window else { return }
            func table(in view: NSView) -> GitHistoryTable.Table? { view as? GitHistoryTable.Table ?? view.subviews.lazy.compactMap(table).first }
            if let table = window.contentView.flatMap(table) { window.makeFirstResponder(table) }
        }
    }
}

// MARK: - Choosing

/// A list to choose from, with a field to search it when it is long.
private struct ChoiceList<Item: Hashable>: View {
    let title: String?
    let prompt: String
    let items: [Item]
    /// The field is there from the beginning; otherwise it is when there are many.
    let isSearched: Bool
    @Binding var query: String
    let name: (Item) -> String
    var detail: (Item) -> String = { _ in "" }
    let isCurrent: (Item) -> Bool
    let choose: (Item) -> Void
    @State private var at: Item?
    @FocusState private var focus: Field?
    @Environment(\.colorScheme) private var colorScheme
    private enum Field { case search, list }

    var body: some View {
        let palette = SidebarPalette(scheme: colorScheme)
        VStack(alignment: .leading, spacing: 4) {
            if let title { Text(title).font(.system(size: 11.5)).foregroundStyle(palette.label).padding(.horizontal, 10).padding(.top, 4) }
            if isSearched {
                TextField(prompt, text: $query).textFieldStyle(.plain).autocorrectionDisabled().accessibilityLabel(prompt)
                    .focused($focus, equals: .search).onSubmit { if let at = at ?? items.first { choose(at) } }
                    .padding(.horizontal, 10).frame(height: 28).sidebarCard(palette, radius: 7)
            }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        ForEach(items, id: \.self) { item in
                            Button { choose(item) } label: {
                                HStack(spacing: 8) {
                                    Text(name(item)).lineLimit(1).truncationMode(.middle)
                                    Spacer(minLength: 0)
                                    let detail = detail(item)
                                    if !detail.isEmpty { Text(detail).font(.system(size: 11)).foregroundStyle(palette.label).lineLimit(1).layoutPriority(-1) }
                                    if isCurrent(item) { Image(systemName: "checkmark").font(.system(size: 10, weight: .semibold)).foregroundStyle(palette.label) }
                                }
                                .padding(.horizontal, 10).frame(height: 28).contentShape(Rectangle())
                                .background(at == item ? palette.hover : .clear, in: RoundedRectangle(cornerRadius: 8))
                            }
                            .buttonStyle(SidebarRowStyle(palette: palette))
                            .accessibilityAddTraits(isCurrent(item) ? .isSelected : [])
                            .help(name(item))
                            .id(item)
                        }
                    }
                }
                .frame(height: min(360, max(28, CGFloat(items.count) * 29)))
                .onAppear { if let current = items.first(where: isCurrent) { at = current; proxy.scrollTo(current, anchor: .center) } }
                .onChange(of: at) { _, item in if let item { proxy.scrollTo(item) } }
                .onChange(of: items) { _, items in if at.map(items.contains) != true { at = query.isEmpty ? nil : items.first } }
            }
        }
        .font(.system(size: 13)).foregroundStyle(palette.text)
        .padding(6).frame(width: 280)
        .focusable(!isSearched).focusEffectDisabled().focused($focus, equals: .list)
        .onAppear { focus = isSearched ? .search : .list }
        .onKeyPress(keys: [.upArrow, .downArrow]) { press in
            guard !items.isEmpty else { return .handled }
            let now = at.flatMap(items.firstIndex)
            at = items[press.key == .downArrow ? min(items.count - 1, (now ?? -1) + 1) : max(0, (now ?? items.count) - 1)]
            return .handled
        }
        .onKeyPress(.return) {
            guard let at else { return .ignored }
            choose(at)
            return .handled
        }
    }
}

private struct BranchChoice: View {
    @ObservedObject var history: GitHistory
    let title: String?
    let current: String
    /// Before the branches.
    let first: [String]
    let choose: (String) -> Void
    @State private var query = ""

    var body: some View {
        // Local ones, then remote ones, as they come.
        let all = first + (history.repository?.branches.map(\.name) ?? [])
        let text = query.trimmingCharacters(in: .whitespaces)
        ChoiceList(title: title, prompt: history.t("Buscar ramas"), items: text.isEmpty ? all : all.filter { $0.localizedCaseInsensitiveContains(text) },
                   isSearched: all.count > 12, query: $query, name: { $0 }, isCurrent: { $0 == current }, choose: choose)
    }
}

/// Which commit another one is compared with.
struct CommitChoice: View {
    @ObservedObject var history: GitHistory
    let commit: GitLog.Commit
    let choose: (GitLog.Commit?) -> Void
    @State private var query = ""
    @State private var found: [GitLog.Commit] = []

    var body: some View {
        let names = Dictionary(found.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        ChoiceList(title: history.t("¿Con qué commit?"), prompt: history.t("Buscar en mensajes o autores"), items: found.map(\.id).filter { $0 != commit.id }, isSearched: true,
                   query: $query, name: { names[$0].map { $0.subject.isEmpty ? $0.short : $0.subject } ?? "" }, detail: { names[$0]?.short ?? "" }, isCurrent: { _ in false }) { choose(names[$0]) }
            .task(id: query) {
                do { if let list = try await history.commits(like: query) { found = Array(list.prefix(1000)) } } catch { history.bench?.notify(error.localizedDescription); choose(nil) }
            }
    }
}

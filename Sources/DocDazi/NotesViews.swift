import AppKit
import SwiftUI

/// The remarks, beside the text: what waits for the user first, and at the foot who they go to.
struct NotesColumn: View {
    static let width: CGFloat = 320
    @ObservedObject var notes: Notes
    @ObservedObject var prefs: AppPreferences
    @State private var solvedOpen = false

    private func t(_ key: String) -> String { prefs.t(key) }
    private func t(_ key: String, _ values: CVarArg...) -> String { String(format: prefs.t(key), arguments: values) }

    var body: some View {
        let mine = notes.mine
        let solved = mine.filter { $0.state == .solved }
        let groups = [
            ("Por revisar", mine.filter { $0.state == .replied }),
            ("Sin enviar", mine.filter { $0.state == .draft }),
            ("Copiadas para la IA", mine.filter { $0.state == .copied }),
            ("Enviadas a la IA", mine.filter(\.isPending))
        ].filter { !$0.1.isEmpty }
        let unfinished = notes.compose == nil ? notes.book.draft.flatMap { $0.isEmpty ? nil : $0 } : nil
        VStack(spacing: 0) {
            HStack {
                Text(t("NOTAS")).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(.secondary)
                Spacer()
                Button { notes.isOpen = false } label: { Image(systemName: "xmark").font(.system(size: 10, weight: .semibold)).frame(width: 22, height: 22).contentShape(Rectangle()) }
                    .buttonStyle(.plain).foregroundStyle(.secondary).tip(t("Ocultar las notas")).accessibilityLabel(t("Ocultar las notas"))
            }
            .padding(.leading, 16).padding(.trailing, 10).padding(.top, 6)
            ScrollViewReader { scroll in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        if let unfinished { UnfinishedCard(draft: unfinished, notes: notes, prefs: prefs) }
                        ForEach(groups, id: \.0) { title, own in
                            heading(t(title), own.count)
                            ForEach(own) { NoteCard(note: $0, notes: notes, prefs: prefs).id($0.id) }
                        }
                        if groups.isEmpty, unfinished == nil, solved.isEmpty { hint(t("Selecciona un texto o haz clic en una celda para escribir una nota.")) }
                        if !solved.isEmpty {
                            Button { solvedOpen.toggle() } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).rotationEffect(.degrees(solvedOpen ? 90 : 0))
                                    heading(t("Resueltas"), solved.count)
                                }.contentShape(Rectangle())
                            }.buttonStyle(.plain).foregroundStyle(.secondary)
                            if solvedOpen { ForEach(solved) { NoteCard(note: $0, notes: notes, prefs: prefs).id($0.id) } }
                        }
                        if notes.elsewhere > 0 { hint(t("En otras carpetas hay más notas: %d", notes.elsewhere)) }
                    }
                    .padding(.horizontal, 10).padding(.bottom, 12)
                }
                .onChange(of: notes.current, initial: true) { _, id in if let id { scroll.scrollTo(id) } }
            }
            NotesFoot(notes: notes, prefs: prefs)
        }
        .font(.system(size: 12.5))
        .accessibilityElement(children: .contain).accessibilityLabel(t("Notas"))
    }

    private func heading(_ title: String, _ count: Int) -> some View {
        HStack(spacing: 6) { Text(title).fontWeight(.semibold); Text("\(count)").monospacedDigit() }
            .font(.system(size: 11.5)).foregroundStyle(.secondary).padding(.horizontal, 6).padding(.top, 6)
    }
    private func hint(_ text: String) -> some View {
        Text(text).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).padding(6)
    }
}

/// Who the remarks go to, and what became of those that went.
private struct NotesFoot: View {
    @ObservedObject var notes: Notes
    @ObservedObject var prefs: AppPreferences

    private func t(_ key: String) -> String { prefs.t(key) }
    private func t(_ key: String, _ values: CVarArg...) -> String { String(format: prefs.t(key), arguments: values) }

    var body: some View {
        let progress = notes.progress, count = notes.drafts.count
        if progress != nil || count > 0 {
            VStack(alignment: .leading, spacing: 8) {
                if let progress {
                    let later = count == 0 || progress.hasFailed ? "" : ". " + (count == 1 ? t("La nota nueva se enviará después") : t("Las %d notas nuevas se enviarán después", count))
                    state(progress.hasFailed ? .bad : .busy, says(progress) + later)
                    if progress.hasFailed {
                        if notes.sessions.isEmpty { copy(t("Copiar para la IA"), main: true) } else {
                            pick
                            ViewThatFits(in: .horizontal) {
                                HStack(spacing: 6) { again; copy(t("Copiar para la IA"), main: false) }
                                VStack(spacing: 6) { again; copy(t("Copiar para la IA"), main: false) }
                            }
                        }
                    }
                } else if !notes.sessions.isEmpty {
                    pick
                    if let target = notes.target {
                        state(.live, target.presence == .busy ? t("%@ está trabajando: las recibirá al terminar", target.name) : t("%@ espera tus notas", target.name))
                    }
                    send(count == 1 ? t("Enviar 1 nota a la IA") : t("Enviar %d notas a la IA", count))
                } else {
                    state(.none, notes.isLooking ? t("Mirando si hay una IA esperando…") : t("Ninguna IA está esperando. Cópialas y pégalas en tu conversación con la IA."))
                    copy(count == 1 ? t("Copiar 1 nota para la IA") : t("Copiar %d notas para la IA", count), main: true)
                    Button(t("Que la IA las reciba sola…")) { notes.isConnecting = true }.buttonStyle(.link).font(.system(size: 12))
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .top) { Rectangle().fill(Color.primary.opacity(0.08)).frame(height: 1) }
            // What takes a while is told by the clock.
            .task(id: progress != nil) {
                while progress != nil, !Task.isCancelled {
                    notes.tick()
                    // Ends early only when this is no longer on the screen.
                    try? await Task.sleep(for: .seconds(5))
                }
            }
        }
    }

    private var again: some View { send(t("Enviar otra vez")) }

    private func send(_ label: String) -> some View {
        Button { Task { await notes.send() } } label: { Text(label).frame(maxWidth: .infinity) }
            .buttonStyle(ChangeButtonStyle(prominent: true)).disabled(notes.target == nil).tip("⇧⌘↩")
    }

    @ViewBuilder private func copy(_ label: String, main: Bool) -> some View {
        let button = Button { Task { await notes.copy() } } label: { Text(label).frame(maxWidth: .infinity) }.buttonStyle(ChangeButtonStyle(prominent: main))
        if main { button.tip("⇧⌘↩") } else { button }
    }

    /// Asked for where there is a choice, or where it is not clear.
    @ViewBuilder private var pick: some View {
        if notes.sessions.count > 1 || notes.target == nil {
            Picker(t("A qué IA enviarlas"), selection: Binding(get: { notes.target?.key ?? "" }, set: { key in if !key.isEmpty { Task { await notes.choose(key) } } })) {
                Text(t("Elige una IA…")).tag("")
                ForEach(notes.sessions, id: \.key) { Text(notes.name(of: $0)).tag($0.key) }
            }
            .labelsHidden().accessibilityLabel(t("A qué IA enviarlas"))
        }
    }

    private enum Dot { case none, live, busy, bad }
    private func state(_ dot: Dot, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Circle().fill(dot == .live ? Color.green : dot == .busy ? prefs.accentColor : dot == .bad ? Color(nsColor: MDColors.caution) : Color.primary.opacity(0.3))
                .frame(width: 7, height: 7)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
        .font(.system(size: 12)).foregroundStyle(Color.primary.opacity(0.75))
        .accessibilityElement(children: .combine).accessibilityAddTraits(.updatesFrequently)
    }

    private func says(_ progress: NoteProgress) -> String {
        let left = progress.left, name = progress.name
        switch progress.kind {
        case .looking: return t("Buscando a %@…", name)
        case .sending: return t("Enviadas. Esperando a que %@ las reciba…", name)
        case .queued: return t("En cola: %@ está trabajando y las recibirá al terminar", name)
        case .taken: return t("Enviadas. Esperando a que %@ confirme que las recibió…", name)
        case .working: return left == 1 ? t("Recibidas. La IA está en ello: queda 1") : t("Recibidas. La IA está en ello: quedan %d", left)
        case .missed: return left == 1 ? t("No llegó: %@ ya no está esperando. La nota sigue aquí.", name) : t("No llegaron: %@ ya no está esperando. Las %d notas siguen aquí.", name, left)
        case .unconfirmed: return left == 1 ? t("%@ no ha confirmado que la recibió. La nota sigue aquí.", name) : t("%@ no ha confirmado que las recibió. Las %d notas siguen aquí.", name, left)
        case .stopped: return left == 1 ? t("La IA se detuvo y falta 1 respuesta") : t("La IA se detuvo y faltan %d respuestas", left)
        case .quiet: return t("Hace 10 minutos que la IA no da señales. Faltan: %d", left)
        }
    }
}

/// What a remark is about: where it is, and the words.
struct NoteQuote: View {
    let file: String
    let place: NotePlace
    let secret: Bool
    var number: Int?
    let prefs: AppPreferences
    private func t(_ key: String) -> String { prefs.t(key) }

    private var whereabouts: String {
        let at = if let cell = place.cell { String(format: t("%@, columna “%@”"), cell.row.isEmpty ? "—" : cell.row, cell.name.isEmpty ? "\(cell.column + 1)" : cell.name) }
            else if !secret, !place.quote.isEmpty { place.heading }
            else if place.end == place.start + 1 { String(format: t("línea %d"), place.end) }
            else { String(format: t("líneas %d–%d"), place.start + 1, place.end) }
        return [number.map(String.init) ?? "", (file as NSString).lastPathComponent, at].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: whereabouts).font(.system(size: 11.5)).foregroundStyle(.secondary)
            Text(verbatim: secret ? t("Puede contener claves: solo se anota la línea") : !place.quote.isEmpty ? place.quote : t(place.cell != nil ? "vacío" : "Sin texto"))
                .font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(2)
                .padding(.leading, 9)
                .overlay(alignment: .leading) { Rectangle().fill(Color(nsColor: MDColors.pin)).frame(width: 3) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct Card: ViewModifier {
    var current = false
    var dashed = false
    let accent: Color
    func body(content: Content) -> some View {
        content.padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(current ? accent : Color.primary.opacity(0.13), style: StrokeStyle(lineWidth: 1, dash: dashed ? [4, 3] : [])) }
    }
}

/// The one that was not finished.
private struct UnfinishedCard: View {
    let draft: NoteDraft
    @ObservedObject var notes: Notes
    let prefs: AppPreferences
    @State private var anchor = Anchor()

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(prefs.t("A medias")).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.secondary).padding(.horizontal, 6)
            VStack(alignment: .leading, spacing: 9) {
                NoteQuote(file: draft.file, place: draft.place, secret: draft.secret, prefs: prefs)
                Text(verbatim: draft.words).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 6) {
                    Button(prefs.t("Seguir escribiendo")) { notes.compose(at: anchor.view.bounds, of: anchor.view) }
                    Button(prefs.t("Descartar")) { Task { await notes.drop() } }
                }.buttonStyle(ChangeButtonStyle())
            }
            .modifier(Card(dashed: true, accent: prefs.accentColor))
            .background(AnchorView(anchor: anchor))
        }
    }

    /// What the window to write in is shown beside.
    private final class Anchor { let view = NSView() }
    private struct AnchorView: NSViewRepresentable {
        let anchor: Anchor
        func makeNSView(context: Context) -> NSView { anchor.view }
        func updateNSView(_ view: NSView, context: Context) {}
    }
}

private struct NoteCard: View {
    let note: Note
    @ObservedObject var notes: Notes
    let prefs: AppPreferences
    /// Text being typed into the card; `more`: asking again.
    @State private var editing: (words: String, more: Bool)?
    @State private var comparing = false

    private func t(_ key: String) -> String { prefs.t(key) }

    private var place: Notes.Whereabouts? { notes.whereabouts(of: note) }
    private var found: FoundNote? { if case .found(let found) = place { found } else { nil } }
    private var isAnswered: Bool { note.state == .replied || note.state == .copied }
    private var changed: FoundNote? { found.flatMap { !note.secret && ($0.standing == .changed || $0.standing == .gone) ? $0 : nil } }
    private var hint: String? {
        guard let place, note.state != .solved else { return nil }
        guard let found else { return t("El archivo ya no está") }
        if note.secret { return found.standing == .lost ? t("El archivo cambió: la línea puede ser otra") : nil }
        if isAnswered, changed != nil { return nil }
        if found.standing == .gone { return t("Este texto ya no está") }
        return found.standing != .same || !found.quoted ? t("Este texto ya cambió") : nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Button { notes.go(to: note) } label: {
                VStack(alignment: .leading, spacing: 4) {
                    NoteQuote(file: note.file, place: note.place, secret: note.secret, number: note.id, prefs: prefs)
                    if let hint { Text(hint).font(.system(size: 11.5)).foregroundStyle(Color(nsColor: MDColors.warning)) }
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).tip(t("Ir a este lugar"))
            // Plain text, whoever wrote it.
            ForEach(Array(note.messages.enumerated()), id: \.offset) { _, message in
                VStack(alignment: .leading, spacing: 2) {
                    Text(message.ai ? "AI" : t("Tú")).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                    Text(verbatim: message.text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
                .padding(message.ai ? 8 : 0).frame(maxWidth: .infinity, alignment: .leading)
                .background(message.ai ? Color.primary.opacity(0.05) : .clear, in: RoundedRectangle(cornerRadius: 8))
            }
            if comparing, let changed { NoteCompare(was: changed.was, now: changed.now, prefs: prefs) }
            if let editing { editor(editing) } else if !note.isPending { buttons }
        }
        .modifier(Card(current: notes.current == note.id, accent: prefs.accentColor))
    }

    private var buttons: some View {
        HStack(spacing: 6) {
            switch note.state {
            case .draft:
                Button(t("Editar")) { editing = (note.messages.last!.text, false) }
                Button(t("Borrar")) { Task { await notes.remove(note.id) } }
            case .solved:
                Button(t("Reabrir")) { Task { await notes.reopen(note.id) } }
                Button(t("Borrar")) { Task { await notes.remove(note.id) } }
            default:
                if changed != nil {
                    Button(t("Comparar")) { comparing.toggle() }.buttonStyle(ChangeButtonStyle(active: comparing ? prefs.accentColor : nil))
                        .accessibilityAddTraits(comparing ? .isSelected : [])
                }
                Button(t("Resuelta")) { Task { await notes.solve(note.id) } }
                Button(t("Pedir más")) { editing = ("", true) }
            }
        }.buttonStyle(ChangeButtonStyle()).lineLimit(1).fixedSize()
    }

    private func editor(_ own: (words: String, more: Bool)) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            NoteField(words: own.words, placeholder: t("¿Qué falta por cambiar?"), label: t(own.more ? "¿Qué falta por cambiar?" : "Editar la nota"),
                      onType: { editing?.words = $0 }, onAdd: save, onEscape: { editing = nil })
                .frame(height: 76)
            HStack(spacing: 6) {
                Button(t(own.more ? "Añadir" : "Guardar"), action: save).buttonStyle(ChangeButtonStyle(prominent: true)).tip("⌘↩")
                Button(t("Cancelar")) { editing = nil }.buttonStyle(ChangeButtonStyle())
            }
        }
    }

    private func save() {
        guard let own = editing, case let words = own.words.trimmingCharacters(in: .whitespacesAndNewlines), !words.isEmpty else { return }
        editing = nil
        comparing = false
        Task { if own.more { await notes.askAgain(note.id, words) } else { await notes.edit(note.id, words) } }
    }
}

/// What stood there when the remark was handed on, and what does now.
private struct NoteCompare: View {
    let was: String
    let now: String
    let prefs: AppPreferences

    var body: some View {
        let old = NSAttributedString(string: was), new = NSAttributedString(string: now)
        let before = WordDiff.words(in: old, NSRange(location: 0, length: old.length)), after = WordDiff.words(in: new, NSRange(location: 0, length: new.length))
        let found = WordDiff.compare(before, after)
        VStack(spacing: 0) {
            side("Al enviarla", was, found.map { WordDiff.ranges($0.old, of: before) } ?? [], MDColors.gone, strike: true).background(Color(nsColor: MDColors.goneSoft))
            side("Ahora", now, found.map { WordDiff.ranges($0.now, of: after) } ?? [], MDColors.new, strike: false).background(Color(nsColor: MDColors.newSoft))
        }
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(Color.primary.opacity(0.1)) }
    }

    private func side(_ title: String, _ text: String, _ marked: [NSRange], _ color: NSColor, strike: Bool) -> some View {
        var shown = AttributedString(text)
        for range in marked {
            guard let own = Range(range, in: shown) else { continue }
            shown[own].backgroundColor = Color(nsColor: color)
            if strike { shown[own].strikethroughStyle = .single }
        }
        return VStack(alignment: .leading, spacing: 2) {
            Text(prefs.t(title)).font(.system(size: 11)).foregroundStyle(.secondary)
            ViewThatFits(in: .vertical) {
                words(text.isEmpty ? AttributedString(prefs.t("vacío")) : shown)
                ScrollView { words(shown) }
            }.frame(maxHeight: 200)
        }
        .padding(.horizontal, 10).padding(.vertical, 6).frame(maxWidth: .infinity, alignment: .leading)
    }
    private func words(_ text: AttributedString) -> some View { Text(text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true) }
}

/// Where a remark is written, beside what it is about. Closing it keeps the words.
@MainActor
final class ComposePopover: NSObject, NSPopoverDelegate {
    private let popover = NSPopover()
    private weak var notes: Notes?

    init(_ notes: Notes, at rect: NSRect, of view: NSView) {
        self.notes = notes
        super.init()
        // Looking something up in another app does not close it.
        popover.behavior = .semitransient
        popover.delegate = self
        popover.contentViewController = NSHostingController(rootView: ComposeView(notes: notes, prefs: .shared))
        popover.show(relativeTo: rect, of: view, preferredEdge: .maxY)
        popover.contentViewController?.view.window?.makeKey()
    }

    /// Told at once, so that what comes next does not meet it.
    func close() {
        let notes = notes
        self.notes = nil
        notes?.closed(self)
        popover.close()
    }

    func popoverWillClose(_ notification: Notification) {
        notes?.closed(self)
        notes = nil
    }
}

struct ComposeView: View {
    @ObservedObject var notes: Notes
    @ObservedObject var prefs: AppPreferences
    private func t(_ key: String) -> String { prefs.t(key) }

    var body: some View {
        if let draft = notes.book.draft {
            VStack(alignment: .leading, spacing: 10) {
                NoteQuote(file: draft.file, place: draft.place, secret: draft.secret, prefs: prefs)
                NoteField(words: draft.words, placeholder: t("¿Qué debe cambiar la IA?"), label: t("Escribir una nota"), onType: notes.type, onAdd: add, onEscape: { notes.compose?.close() })
                    .frame(height: 84)
                HStack(spacing: 6) {
                    Button(t("Añadir"), action: add).buttonStyle(ChangeButtonStyle(prominent: true)).disabled(draft.isEmpty)
                    Button(t("Cerrar")) { notes.compose?.close() }.buttonStyle(ChangeButtonStyle())
                    Text(draft.isEmpty ? "⌘↩" : t("⌘↩ la añade; si cierras, queda a medias")).font(.system(size: 11)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(14).frame(width: 336)
        }
    }

    private func add() { Task { await notes.add() } }
}

/// A few lines to type in: ⌘↩ is done, Escape leaves. A plain text view, because what an input method is still
/// putting together counts as typed for the placeholder and its Escape is its own.
struct NoteField: NSViewRepresentable {
    let words: String
    let placeholder: String
    let label: String
    let onType: (String) -> Void
    let onAdd: () -> Void
    let onEscape: () -> Void

    final class Field: NSTextView {
        var placeholder = ""
        var onAdd: () -> Void = {}
        var onEscape: () -> Void = {}

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            // Once the window it came in is shown.
            DispatchQueue.main.async { [weak self] in
                guard let self, let window else { return }
                window.makeFirstResponder(self)
                setSelectedRange(NSRange(location: (string as NSString).length, length: 0))
            }
        }
        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            guard window?.firstResponder === self, event.charactersIgnoringModifiers == "\r",
                  event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command else { return super.performKeyEquivalent(with: event) }
            onAdd()
            return true
        }
        override func cancelOperation(_ sender: Any?) { onEscape() }
        override func didChangeText() {
            super.didChangeText()
            needsDisplay = true
        }
        override func draw(_ dirtyRect: NSRect) {
            super.draw(dirtyRect)
            guard string.isEmpty else { return }
            NSAttributedString(string: placeholder, attributes: [.font: font!, .foregroundColor: NSColor.placeholderTextColor])
                .draw(at: NSPoint(x: textContainerOrigin.x + textContainer!.lineFragmentPadding, y: textContainerOrigin.y))
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var onType: (String) -> Void
        init(_ onType: @escaping (String) -> Void) { self.onType = onType }
        func textDidChange(_ notification: Notification) { onType((notification.object as! NSTextView).string) }
    }
    func makeCoordinator() -> Coordinator { Coordinator(onType) }

    func makeNSView(context: Context) -> NSScrollView {
        let field = Field(frame: .zero)
        field.isRichText = false
        field.allowsUndo = true
        field.font = .systemFont(ofSize: 13)
        field.textContainerInset = NSSize(width: 4, height: 7)
        field.isVerticallyResizable = true
        field.autoresizingMask = [.width]
        field.textContainer?.widthTracksTextView = true
        field.isAutomaticQuoteSubstitutionEnabled = false
        field.isAutomaticDashSubstitutionEnabled = false
        field.string = words
        field.delegate = context.coordinator
        field.setAccessibilityLabel(label)
        let scroll = NSScrollView()
        scroll.documentView = field
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.borderType = .noBorder
        scroll.wantsLayer = true
        scroll.layer?.cornerRadius = 7
        scroll.layer?.borderWidth = 1
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let field = scroll.documentView as! Field
        context.coordinator.onType = onType
        field.placeholder = placeholder
        field.onAdd = onAdd
        field.onEscape = onEscape
        scroll.layer?.borderColor = NSColor.gray.withAlphaComponent(0.45).cgColor
    }
}

/// One sentence to give to the AI, which then connects itself.
struct ConnectSheet: View {
    @ObservedObject var notes: Notes
    @ObservedObject var prefs: AppPreferences
    @State private var how: SeenHelper.HowToConnect?
    @State private var failure: String?
    private func t(_ key: String) -> String { prefs.t(key) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(t("Que la IA reciba tus notas sola")).font(.system(size: 18, weight: .semibold))
            if let how, !how.stays {
                Label(t("DocDazi se está ejecutando desde un sitio temporal, y lo que se anotara aquí dejaría de funcionar. Muévelo a la carpeta Aplicaciones, ábrelo desde allí y vuelve aquí."), systemImage: "exclamationmark.triangle")
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text(t("Copia esto y pégaselo a Claude Code. Te enseñará lo que va a escribir y no escribe nada hasta que digas que sí. Se hace una sola vez."))
                    .fixedSize(horizontal: false, vertical: true)
                Text(verbatim: failure ?? how.map(notes.connectText) ?? " ")
                    .font(.system(size: 12, design: .monospaced)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
                Text("\(t("Funciona con Claude Code. Con otras IA, usa el botón de copiar.")) \(t("Para quitarlo, ejecuta lo mismo con disconnect en vez de connect."))")
                    .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button(t("Cerrar")) { notes.isConnecting = false }.keyboardShortcut(.cancelAction)
                if how?.stays != false {
                    Button(t("Copiar")) { if let how { notes.copyConnectText(how) } }.keyboardShortcut(.defaultAction).disabled(how == nil)
                }
            }
        }
        .padding(24).frame(width: 520)
        .tint(prefs.accentColor)
        .task { do { how = try await SeenHelper.shared.howToConnect() } catch { failure = error.localizedDescription } }
    }
}

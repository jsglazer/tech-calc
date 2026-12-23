import SwiftUI
import TechCalcCore

/// The app's screens, behind one sidebar.
///
/// macOS is the v1 ship target; platform differences stay inside `#if os(...)`. The iOS layout
/// only has to compile and launch.
public enum Screen: String, CaseIterable, Identifiable, Hashable {
    case calculator = "Calculator"
    case lists = "Lists"
    case matrices = "Matrices"
    case statTests = "Stat Tests"
    case finance = "Finance"
    case mode = "Mode"

    public var id: String { rawValue }

    /// The screen a keypad menu key asks for. The core names a destination; this is the one
    /// place that says which screen it is.
    init(_ destination: KeypadDestination) {
        switch destination {
        case .calculator: self = .calculator
        case .lists: self = .lists
        case .matrices: self = .matrices
        case .statTests: self = .statTests
        case .finance: self = .finance
        case .mode: self = .mode
        }
    }

    var symbol: String {
        switch self {
        case .calculator: "function"
        case .lists: "list.number"
        case .matrices: "tablecells"
        case .statTests: "chart.bar"
        case .finance: "dollarsign.circle"
        case .mode: "gearshape"
        }
    }
}

public struct CalculatorScreen: View {
    @Bindable private var model: CalculatorModel
    @Environment(\.colorScheme) private var systemScheme
    #if os(iOS)
    // NavigationSplitView's columnVisibility changed state correctly (confirmed by logging) but
    // never rendered the push on-device — a stack-based push sidesteps that split-view machinery
    // entirely and is the more idiomatic iPhone pattern besides.
    @State private var path: [Screen]
    #endif

    public init(model: CalculatorModel) {
        _model = Bindable(wrappedValue: model)
        #if os(iOS)
        // Launch straight into the model's screen (the calculator by default) with the menu one
        // Back tap away, rather than landing on the menu.
        _path = State(initialValue: [model.screen])
        #endif
    }

    /// The screen selection lives on the model because the keypad's menu keys move it too.
    private var palette: CalculatorPalette {
        CalculatorPalette.resolve(theme: model.theme, systemScheme: systemScheme)
    }

    private static var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
    }

    private var versionFooter: some View {
        Text("v\(Self.appVersion)")
            .font(.caption)
            .foregroundStyle(Color.gray.opacity(0.6))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
    }

    public var body: some View {
        #if os(macOS)
        NavigationSplitView {
            List(Screen.allCases, selection: Binding(
                get: { model.screen },
                set: { model.screen = $0 ?? model.screen }
            )) { item in
                Label(item.rawValue, systemImage: item.symbol).tag(item)
            }
            .navigationSplitViewColumnWidth(min: 160, ideal: 180)
            .safeAreaInset(edge: .bottom) { versionFooter }
        } detail: {
            destination(for: model.screen)
        }
        .environment(\.palette, palette)
        // Not `.preferredColorScheme`: on macOS, going back to `nil` there leaves the window in the
        // last forced look, so System would stay dark after Cyan Dark.
        .onChange(of: model.theme, initial: true) { NSApplication.shared.appearance = model.theme.appearance }
        .frame(minWidth: KeypadMetrics.padWidth, minHeight: 780)
        #else
        NavigationStack(path: $path) {
            List(Screen.allCases) { item in
                Button {
                    model.screen = item
                    path = [item]
                } label: {
                    Label(item.rawValue, systemImage: item.symbol)
                }
            }
            .safeAreaInset(edge: .bottom) { versionFooter }
            .navigationDestination(for: Screen.self) { item in
                destination(for: item)
            }
            .navigationTitle("TechCalc")
        }
        // Keeps the keypad's own menu keys (which jump screens by setting `model.screen`
        // directly, from inside an already-pushed screen) in sync with the stack.
        .onChange(of: model.screen) { _, newValue in
            path = [newValue]
        }
        .environment(\.palette, palette)
        .preferredColorScheme(model.theme.colorScheme)
        #endif
    }

    /// The editors write to the calculator, so they wait while a line is being evaluated. The
    /// calculator pane stays live: that is where the evaluation is stopped.
    private func destination(for screen: Screen) -> some View {
        content(for: screen)
            .disabled(model.isEvaluating && screen != .calculator)
    }

    @ViewBuilder
    private func content(for screen: Screen) -> some View {
        switch screen {
        case .calculator: CalculatorPane(model: model)
        case .lists: ListEditorScreen(model: model)
        case .matrices: MatrixEditorScreen(model: model)
        case .statTests: StatTestsScreen(model: model)
        case .finance: TVMSolverScreen(model: model)
        case .mode: ModeScreen(model: model)
        }
    }
}

/// The calculator surface: history above, entry line below, keypad at the bottom.
struct CalculatorPane: View {
    let model: CalculatorModel
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(spacing: 0) {
            HistoryPane(model: model)
            Divider()
            StorageNotice(model: model)
            EntryLine(model: model)
            KeypadView(model: model)
        }
        .background(palette.background)
        #if os(iOS)
        // A plain .navigationTitle can't be resized — the standard inline title runs ~17pt, so
        // this stands in at 70% of that to give the now-taller number pad more room.
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Text("TechCalc").font(.system(size: 12, weight: .semibold))
            }
            ToolbarItem {
                Button("Copy as Markdown") { model.copyToPasteboard(model.markdownExport) }
            }
        }
        #else
        .navigationTitle("TechCalc")
        .toolbar {
            ToolbarItem {
                Button("Copy as Markdown") { model.copyToPasteboard(model.markdownExport) }
            }
        }
        #endif
    }
}

/// The result history, typeset.
///
/// Each row draws the shape TechCalcCore laid out from the evaluator's own AST. A row that could
/// not be parsed back — or that errored — falls back to the plain text the calculator showed, so
/// nothing is ever blank.
struct HistoryPane: View {
    let model: CalculatorModel
    @Environment(\.palette) private var palette

    // Shrunk from 13/17 so the pane still reads comfortably at the height left over once the
    // number pad grew.
    private let entryFontSize: CGFloat = 11
    private let resultFontSize: CGFloat = 14

    /// The right column is the original single-column feed, unchanged, just capped at six rows:
    /// entries flow in at its bottom exactly as they always did. Once a seventh arrives, the entry
    /// at the top of that six — the one about to be crowded out — moves instead into the bottom of
    /// the left column, which is a plain growing archive of everything that has aged out this way.
    private static let activeRowCount = 6

    private var archiveEntries: [HistoryEntry] {
        Array(model.entries.dropLast(min(Self.activeRowCount, model.entries.count)))
    }

    private var activeEntries: [HistoryEntry] {
        Array(model.entries.suffix(Self.activeRowCount))
    }

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            scrollingColumn(archiveEntries)
            Divider()
            scrollingColumn(activeEntries)
        }
        .background(palette.display)
    }

    /// Each column pins to its own bottom as it grows — the archive when something ages into it,
    /// the active column when a fresh result arrives — exactly like the single-column feed used to.
    private func scrollingColumn(_ entries: [HistoryEntry]) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                column(entries)
                    .padding([.horizontal, .top], 8)
            }
            // Watches the newest row rather than the count, which stops changing once the active
            // column is full.
            .onChange(of: entries.last?.id, initial: true) {
                if let last = entries.last { proxy.scrollTo(last.id, anchor: .bottom) }
            }
        }
    }

    private func column(_ entries: [HistoryEntry]) -> some View {
        LazyVStack(alignment: .trailing, spacing: 0) {
            ForEach(entries) { entry in
                VStack(alignment: .trailing, spacing: 2) {
                    typeset(model.inputNode(for: entry), fallback: entry.input, size: entryFontSize)
                        .foregroundStyle(palette.displaySecondaryText)
                        .onTapGesture { model.insert(entry: entry, useResult: false) }

                    typeset(model.resultNode(for: entry), fallback: entry.display, size: resultFontSize)
                        .foregroundStyle(entry.isError ? palette.errorText : palette.displayText)
                        .onTapGesture { model.insert(entry: entry, useResult: true) }
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
                // The gap belongs to the row, not the stack: `scrollTo` lines up the row's own
                // bottom edge, so a margin outside it would be scrolled out of sight.
                .padding(.bottom, 12)
                .contextMenu {
                    Button("Copy as LaTeX") { model.copyToPasteboard(model.latex(for: entry)) }
                }
                .id(entry.id)
            }
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private func typeset(_ node: TypesetNode?, fallback: String, size: CGFloat) -> some View {
        if let node {
            TypesetMathView(node: node, fontSize: size)
        } else {
            Text(fallback)
                .font(.system(size: size, design: .monospaced))
                .textSelection(.enabled)
        }
    }
}

/// A problem saving or loading the calculator, shown until it is fixed or dismissed.
struct StorageNotice: View {
    let model: CalculatorModel
    @Environment(\.palette) private var palette

    var body: some View {
        if let notice = model.storageNotice {
            HStack(spacing: 8) {
                Text(notice)
                    .font(.caption)
                    .foregroundStyle(palette.errorText)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button("Dismiss") { model.dismissStorageNotice() }
                    .font(.caption)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(palette.display)
        }
    }
}

/// The way out of a long evaluation. It waits a moment before appearing, so an ordinary line,
/// which finishes within a frame, does not make it flash.
struct StopButton: View {
    let model: CalculatorModel
    @State private var isVisible = false

    var body: some View {
        ZStack {
            Color.clear.frame(width: 0, height: 0)
            if isVisible {
                Button("Stop") { model.cancelEvaluation() }
                    .font(.caption)
                    .keyboardShortcut(.cancelAction)
                    .help("Stop this calculation (ON or Esc)")
            }
        }
        .task {
            try? await Task.sleep(for: .milliseconds(300))
            isVisible = !Task.isCancelled
        }
    }
}

/// The editable entry line. Typed text and keypad presses land in the same buffer.
struct EntryLine: View {
    let model: CalculatorModel
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(spacing: 8) {
            editor
                // Was .title3 (~20pt) with 12pt padding — shrunk along with the readout, since at
                // its old size this row alone was eating the space the taller number pad needed.
                .font(.system(size: 15, design: .monospaced))
                .foregroundStyle(palette.displayText)

            if model.isEvaluating {
                StopButton(model: model)
            }

            // The status corner the hardware keeps in its top right: the armed latch, the INS
            // toggle, and the name of the last key pressed that this build does not implement.
            if let unavailable = model.unavailableKeyLabel {
                Text("\(unavailable) — not in this version")
                    .font(.caption)
                    .foregroundStyle(palette.displaySecondaryText)
            }
            if model.isOverwriting {
                statusChip("INS")
            }
            if model.modifier != .none {
                statusChip(model.modifier == .alphaLock ? "A-LOCK" : model.modifier.rawValue.uppercased())
            }
        }
        .padding(8)
        .background(palette.display)
    }

    @ViewBuilder
    private var editor: some View {
        #if os(iOS)
        KeypadEntryField(model: model)
        #else
        TextField("", text: Binding(
            get: { model.entryText },
            set: { model.setEntryText($0) }
        ))
        .textFieldStyle(.plain)
        .onSubmit { model.submit() }
        // Left alone, a one-line field uses these to jump to either end of its text.
        .onKeyPress(.upArrow) { model.move(.up); return .handled }
        .onKeyPress(.downArrow) { model.move(.down); return .handled }
        #endif
    }

    private func statusChip(_ text: String) -> some View {
        Text(text)
            .font(.caption.bold())
            .foregroundStyle(palette.display)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(palette.latchHighlight, in: Capsule())
    }
}

#if os(iOS)
/// The entry line on iPhone and iPad, where the app's own keypad is the keyboard.
///
/// It is drawn rather than being a `TextField`, because focusing a text field raises the system
/// keyboard over the keypad with no way to dismiss it. A hardware keyboard still types here.
private struct KeypadEntryField: View {
    let model: CalculatorModel
    @Environment(\.palette) private var palette
    @FocusState private var isFocused: Bool
    private static let caretID = "caret"

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 0) {
                    Text(model.textBeforeCaret)
                    Rectangle()
                        .fill(palette.latchHighlight)
                        .frame(width: 2, height: 18)
                        .id(Self.caretID)
                    Text(model.textAfterCaret)
                }
                .lineLimit(1)
                .fixedSize()
            }
            .onChange(of: model.textBeforeCaret) { proxy.scrollTo(Self.caretID) }
        }
        .frame(maxWidth: .infinity, minHeight: 20, alignment: .leading)
        .contentShape(Rectangle())
        .contextMenu {
            Button("Copy") { model.copyToPasteboard(model.entryText) }
            Button("Paste") { paste() }
        }
        .focusable()
        .focusEffectDisabled()
        .focused($isFocused)
        .onAppear { isFocused = true }
        .onKeyPress(phases: [.down, .repeat], action: handle)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Entry line")
        .accessibilityValue(model.entryText)
    }

    private func handle(_ press: KeyPress) -> KeyPress.Result {
        if press.modifiers.contains(.command) {
            guard press.key == "v" else { return .ignored }
            paste()
            return .handled
        }
        switch press.key {
        case .return:
            // A held key must not run the calculation over and over.
            if press.phase == .down { model.submit() }
        case .delete: model.backspace()
        case .leftArrow: model.move(.left)
        case .rightArrow: model.move(.right)
        case .upArrow: model.move(.up)
        case .downArrow: model.move(.down)
        default:
            let isText = press.characters.unicodeScalars.allSatisfy {
                $0.properties.generalCategory != .control && $0.properties.generalCategory != .privateUse
            }
            guard isText, !press.characters.isEmpty else { return .ignored }
            model.type(press.characters)
        }
        return .handled
    }

    private func paste() {
        guard let text = UIPasteboard.general.string else { return }
        model.type(text.components(separatedBy: .newlines).joined())
    }
}
#endif

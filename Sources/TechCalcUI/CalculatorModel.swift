import Foundation
import Observation
import TechCalcCore
#if os(macOS)
import AppKit
#elseif os(iOS)
import UIKit
#endif

/// The view model: it owns the edit buffer, the keypad latch and the `Calculator`, and forwards
/// every question of arithmetic, formatting or statistics to TechCalcCore. No computation of any
/// kind happens in this file or in the views that observe it.
@Observable
@MainActor
public final class CalculatorModel {
    public private(set) var calculator: Calculator
    public private(set) var buffer = EditBuffer()
    public private(set) var keypad = KeypadState()
    /// Cursor into `2ND ENTRY` recall; -1 means "not recalling".
    private var recallIndex = -1
    /// Which screen is showing. The keypad's menu keys move it, so it lives with the rest of the
    /// state the keypad drives rather than in the view.
    public var screen: Screen = .calculator
    /// The last face pressed that this build has no feature for, for the status line to name.
    public private(set) var unavailableKeyLabel: String?

    private static let themeDefaultsKey = "TechCalc.theme"

    /// The chosen skin. It is a display preference rather than a calculator MODE setting, so it
    /// is stored beside the document rather than inside it — the saved calculator stays portable.
    public var theme: AppTheme = AppTheme(
        rawValue: UserDefaults.standard.string(forKey: CalculatorModel.themeDefaultsKey) ?? ""
    ) ?? .system {
        didSet { UserDefaults.standard.set(theme.rawValue, forKey: Self.themeDefaultsKey) }
    }

    /// The `STAT TESTS` screen's state: which form is open, what has been typed into it, and what
    /// the last run produced. The values and the result are TechCalcCore types — the screen keeps
    /// no parallel copy of a statistic.
    public var selectedFormID: FunctionID = StatForms.all[0].id
    public var formValues = StatFormValues()
    public private(set) var formReport: StatFormReport?
    public private(set) var formErrorName: String?
    /// The TVM solver screen's last error, shown in place of a result.
    public private(set) var financeErrorName: String?

    /// True from ENTER until the result is in. The calculator must not change underneath an
    /// evaluation, because the result replaces it, so every other write waits for this to clear.
    public private(set) var isEvaluating = false
    @ObservationIgnored private var cancellation: EvaluationCancellation?
    /// The evaluation in progress or last finished, for a caller that needs to wait for it.
    @ObservationIgnored private(set) var evaluation: Task<Void, Never>?

    /// Why the last save failed; cleared by the next one that succeeds.
    private var saveFailure: String?
    /// What happened to a saved document that could not be read at launch.
    private var loadNotice: String?
    /// The storage problem to show, if there is one.
    public var storageNotice: String? { saveFailure ?? loadNotice }

    private let store: DocumentStore?

    public init(calculator: Calculator, store: DocumentStore? = nil) {
        self.calculator = calculator
        self.store = store
    }

    /// The app's standard wiring: a seeded generator and a file-backed document.
    public static func makeDefault() -> CalculatorModel {
        let random = SeededRandomSource(seed: 0x5445_4348_4341_4C43)
        do {
            return load(from: DocumentStore(provider: try FileStorageProvider.applicationSupport()), random: random)
        } catch {
            let model = CalculatorModel(calculator: Calculator(random: random))
            model.loadNotice = "Nothing will be saved: \(error.localizedDescription)"
            return model
        }
    }

    /// Opens the stored document. One that cannot be read is set aside before the store is used
    /// again; if even that fails the store is dropped, so the first ENTER cannot overwrite it.
    static func load(from store: DocumentStore, random: RandomSource) -> CalculatorModel {
        if let calculator = try? Calculator.loaded(from: store, random: random) {
            return CalculatorModel(calculator: calculator, store: store)
        }
        let model: CalculatorModel
        do {
            try store.setAsideUnreadableDocument()
            model = CalculatorModel(calculator: Calculator(random: random), store: store)
            model.loadNotice = "The saved calculator could not be read. It was kept as a .bad file and a new one started."
        } catch {
            model = CalculatorModel(calculator: Calculator(random: random))
            model.loadNotice = "The saved calculator could not be read or backed up, so nothing will be saved."
        }
        return model
    }

    public func dismissStorageNotice() {
        saveFailure = nil
        loadNotice = nil
    }

    public var entries: [HistoryEntry] { calculator.history.entries }
    public var entryText: String { buffer.text }
    public var modifier: KeypadModifier { keypad.modifier }
    public var mode: CalculatorMode {
        get { calculator.mode }
        set {
            guard !isEvaluating else { return }
            calculator.mode = newValue
            persist()
        }
    }

    // MARK: - Input

    /// Inserts at the caret. An operator on a blank line continues from the last result, as the
    /// hardware does, instead of requiring it to be retyped.
    public func type(_ text: String) {
        if buffer.text.isEmpty, Tokenizer.isBinaryOperatorSpelling(text) {
            buffer.insert(Tokenizer.answerSpelling)
        }
        buffer.insert(text)
        recallIndex = -1
    }

    /// The entry line either side of the caret, for a view that draws the caret itself.
    public var textBeforeCaret: String { String(buffer.text.prefix(buffer.cursor)) }
    public var textAfterCaret: String { String(buffer.text.dropFirst(buffer.cursor)) }

    public func setEntryText(_ text: String) {
        // A text field also writes back text it was just given; only an edit ends a recall.
        guard text != buffer.text else { return }
        recallIndex = -1
        // Typing an operator onto a blank line continues from the last result exactly as pressing
        // one does — the hardware never makes you retype `Ans` just because you used the keyboard.
        if buffer.text.isEmpty, Tokenizer.isBinaryOperatorSpelling(text) {
            buffer.replace(with: Tokenizer.answerSpelling + text)
            return
        }
        buffer.replace(with: text)
    }

    /// One key press. `KeypadState` resolves which of the key's three printed faces applies, and
    /// this is the only place a face's effect turns into an action — the views press keys and
    /// nothing else.
    public func press(_ key: KeypadKey) {
        let outcome = keypad.activate(key)
        guard let face = outcome.face else { return }
        unavailableKeyLabel = nil
        switch face.effect {
        case .insert(let token):
            type(token)
        case .delete:
            // DEL removes under the caret; at the end of the line there is nothing under it, so
            // it falls back to a backspace, which is what the hardware feels like there.
            if buffer.cursor < buffer.text.count { buffer.delete() } else { buffer.backspace() }
        case .clear:
            clear()
        case .enter:
            submit()
        case .recallEntry:
            recallPreviousEntry()
        case .toggleInsertMode:
            buffer.isOverwriting.toggle()
        case .move(let cursor):
            move(cursor)
        case .open(let destination):
            screen = Screen(destination)
        case .breakEvaluation:
            cancelEvaluation()
        case .unavailable:
            unavailableKeyLabel = face.label
        }
    }

    /// The arrow pad. Left and right walk the entry line; up and down walk the entry history,
    /// as they do on the TI's home screen.
    public func move(_ cursor: KeypadCursor) {
        switch cursor {
        case .left: buffer.moveLeft()
        case .right: buffer.moveRight()
        case .up: recallPreviousEntry()
        case .down: recallNextEntry()
        }
    }

    public var isOverwriting: Bool { buffer.isOverwriting }

    public func backspace() {
        buffer.backspace()
    }

    /// CLEAR erases the entry line; pressed again on an already-empty line, it wipes the whole
    /// display, matching the hardware rather than being a no-op once there's nothing left to type.
    public func clear() {
        if buffer.text.isEmpty {
            clearHistory()
        }
        buffer.clear()
        keypad.clear()
        recallIndex = -1
        unavailableKeyLabel = nil
    }

    /// ENTER. The line is evaluated off the main actor, so a long one leaves the app responsive
    /// and can be stopped. Pressed during an evaluation it does nothing, and the line stays put.
    /// On a blank line it applies the last calculation again, so `2+2` keeps adding 2.
    public func submit() {
        guard !isEvaluating,
              let input = buffer.text.isEmpty ? calculator.repeatedInput : buffer.text else { return }
        buffer.clear()
        keypad.clear()
        recallIndex = -1

        let cancellation = EvaluationCancellation()
        self.cancellation = cancellation
        isEvaluating = true
        evaluation = Task {
            calculator = await Self.entering(input, into: calculator, cancellation: cancellation)
            isEvaluating = false
            persist()
        }
    }

    /// ON: stops the evaluation in progress, which then reports `ERR:BREAK`.
    public func cancelEvaluation() {
        cancellation?.cancel()
    }

    /// The evaluator recurses as deep as the expression does, and a pooled task thread has only
    /// 512 KB of stack, so each line gets a thread of its own with room for the deepest one. At the parser's limits
    /// a release build needs under 2 MB and a debug build about 16 MB; unused stack costs nothing.
    private nonisolated static let evaluationStackSize = 64 << 20

    private nonisolated static func entering(
        _ input: String, into calculator: Calculator, cancellation: EvaluationCancellation
    ) async -> Calculator {
        await withCheckedContinuation { continuation in
            let thread = Thread {
                var updated = calculator
                updated.enter(input, cancellation: cancellation)
                continuation.resume(returning: updated)
            }
            thread.stackSize = evaluationStackSize
            thread.qualityOfService = .userInitiated
            thread.start()
        }
    }

    /// `2ND ENTRY`: step back through previous inputs.
    public func recallPreviousEntry() {
        let inputs = calculator.history.recallableInputs
        guard !inputs.isEmpty else { return }
        recallIndex = min(recallIndex + 1, inputs.count - 1)
        buffer.replace(with: inputs[recallIndex])
    }

    /// The other direction: back down towards the line that was being typed. Stepping past the
    /// most recent entry leaves the line empty, as arrowing back down does on the hardware.
    public func recallNextEntry() {
        let inputs = calculator.history.recallableInputs
        guard recallIndex >= 0 else { return }
        recallIndex -= 1
        buffer.replace(with: recallIndex >= 0 && recallIndex < inputs.count ? inputs[recallIndex] : "")
    }

    /// Tapping a history row puts it back on the entry line.
    public func insert(entry: HistoryEntry, useResult: Bool) {
        buffer.replace(with: useResult ? entry.display : entry.input)
    }

    public func clearHistory() {
        guard !isEvaluating else { return }
        calculator.clearHistory()
        persist()
    }

    // MARK: - Typesetting

    /// The typeset shape of an entry line, and of the result beside it. Both are built by
    /// TechCalcCore from the evaluator's own AST; the view draws what comes back and computes
    /// nothing of its own.
    public func inputNode(for entry: HistoryEntry) -> TypesetNode? {
        TypesetBuilder(formatter: calculator.formatter).node(forInput: entry.input)
    }

    public func resultNode(for entry: HistoryEntry) -> TypesetNode? {
        entry.result.map { TypesetBuilder(formatter: calculator.formatter).node(for: $0.value) }
    }

    // MARK: - Export

    /// Copy as LaTeX, for one row or for the whole pane.
    public func latex(for entry: HistoryEntry) -> String {
        HistoryExport.latex(for: entry, formatter: calculator.formatter)
    }

    public var markdownExport: String {
        HistoryExport.markdown(for: entries, formatter: calculator.formatter)
    }

    /// The one place this module touches a pasteboard. It carries a string the core produced.
    public func copyToPasteboard(_ text: String) {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #elseif os(iOS)
        UIPasteboard.general.string = text
        #endif
    }

    // MARK: - Lists and matrices

    public var lists: [ListName: TIList] { calculator.lists }
    public var matrices: [MatrixName: TIMatrix] { calculator.matrices }

    public func list(_ name: ListName) -> TIList {
        calculator.context.list(name)
    }

    public func setList(_ name: ListName, values: [Double]) {
        guard !isEvaluating else { return }
        calculator.lists[name] = TIList(reals: values)
        persist()
    }

    public func matrix(_ name: MatrixName) -> TIMatrix? {
        calculator.matrices[name]
    }

    /// Resizing and editing both go through `TIMatrix`, whose 1-based accessor is the single
    /// index boundary; the editor never indexes storage itself.
    public func resizeMatrix(_ name: MatrixName, rows: Int, columns: Int) {
        guard !isEvaluating, let resized = try? TIMatrix(rows: rows, columns: columns) else { return }
        var updated = resized
        if let existing = calculator.matrices[name] {
            for row in 1...rows where row <= existing.rows {
                for column in 1...columns where column <= existing.columns {
                    guard let value = try? existing[tiRow: row, tiColumn: column] else { continue }
                    try? updated.set(tiRow: row, tiColumn: column, to: value)
                }
            }
        }
        calculator.matrices[name] = updated
        persist()
    }

    public func setMatrixElement(_ name: MatrixName, row: Int, column: Int, to value: Double) {
        guard !isEvaluating, var matrix = calculator.matrices[name] else { return }
        try? matrix.set(tiRow: row, tiColumn: column, to: Complex(value))
        calculator.matrices[name] = matrix
        persist()
    }

    // MARK: - The TVM solver screen

    public var finance: FinanceVariables {
        get { calculator.context.finance }
        set {
            guard !isEvaluating else { return }
            calculator.context.finance = newValue
            persist()
        }
    }

    /// Solves for one field. The screen chooses the unknown; `Finance` does every bit of the
    /// arithmetic and owns the only mapping from an unknown to a solve.
    public func solveTVM(for field: TVMField) {
        guard !isEvaluating else { return }
        do {
            calculator.context.finance = try Finance.solve(for: field, calculator.context.finance)
            financeErrorName = nil
            persist()
        } catch let error as TIError {
            financeErrorName = error.tiName
        } catch {
            financeErrorName = TIError.syntax.tiName
        }
    }

    // MARK: - The STAT TESTS screens

    /// Runs a form. The result rows are the procedure's own published variables, so the screen and
    /// the entry line report the same numbers.
    public func runForm(_ id: FunctionID) {
        guard !isEvaluating else { return }
        do {
            let report = try StatForms.run(id, values: formValues, context: calculator.context)
            formReport = report
            formErrorName = nil
            // A form result publishes to VARS ▸ Statistics exactly as the command form does.
            calculator.context.statistics.publish(report.published)
        } catch let error as TIError {
            formReport = nil
            formErrorName = error.tiName
        } catch {
            formReport = nil
            formErrorName = TIError.syntax.tiName
        }
    }

    public func selectForm(_ id: FunctionID) {
        selectedFormID = id
        formReport = nil
        formErrorName = nil
    }

    private func persist() {
        guard let store else { return }
        do {
            try calculator.save(to: store)
            saveFailure = nil
        } catch {
            saveFailure = "Not saved: \(error.localizedDescription)"
        }
    }
}

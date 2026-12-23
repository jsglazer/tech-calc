import Foundation
import Testing
import TechCalcCore
@testable import TechCalcUI

@Suite("Calculator model")
@MainActor
struct CalculatorModelTests {

    private func model(provider: StorageProvider = InMemoryStorageProvider()) -> CalculatorModel {
        CalculatorModel.load(from: DocumentStore(provider: provider), random: SeededRandomSource(seed: 1))
    }

    private func enter(_ text: String, in model: CalculatorModel) async {
        model.setEntryText(text)
        model.submit()
        await model.evaluation?.value
    }

    /// Nested sums: 10^12 terms, so it only ever ends by being stopped.
    private let endless = "Σ(Σ(X+Y,X,1,1000000),Y,1,1000000)"

    @Test("ENTER evaluates off the main actor, records the result and saves it")
    func submitRecordsAndSaves() async throws {
        let provider = InMemoryStorageProvider()
        let model = model(provider: provider)
        await enter("2+2→A", in: model)
        #expect(model.entries.last?.display == "4")
        #expect(!model.isEvaluating)
        #expect(model.entryText.isEmpty)
        #expect(try DocumentStore(provider: provider).load().variables["A"] == Complex(4))
    }

    @Test("ENTER on a blank line applies the last calculation again")
    func blankEnterRepeats() async {
        let model = model()
        model.submit()
        #expect(model.entries.isEmpty && !model.isEvaluating)

        await enter("2+2", in: model)
        await enter("", in: model)
        await enter("", in: model)
        #expect(model.entries.map(\.display) == ["4", "6", "8"])
        #expect(model.entries.last?.input == "Ans+2")
    }

    @Test("Up keeps stepping back through every previous line, and down comes back")
    func upWalksTheWholeHistory() async {
        let model = model()
        for line in ["1+1", "2+2", "3+3", "", ""] { await enter(line, in: model) }

        var seen: [String] = []
        for _ in 0..<5 {
            model.move(.up)
            // The Mac's text field echoes what it is given; that must not restart the recall.
            model.setEntryText(model.entryText)
            seen.append(model.entryText)
        }
        #expect(seen == ["Ans+3", "3+3", "2+2", "1+1", "1+1"])
        model.move(.down)
        #expect(model.entryText == "2+2")

        // An edit starts the recall over from the newest line.
        model.setEntryText("9")
        model.move(.up)
        #expect(model.entryText == "Ans+3")
        model.move(.down)
        #expect(model.entryText.isEmpty)
    }

    @Test("Typing goes in at the caret, and an operator on a blank line continues from Ans")
    func typingAtTheCaret() {
        let model = model()
        model.type("*")
        model.type("3")
        model.move(.left)
        model.type("2")
        #expect(model.textBeforeCaret == "Ans*2")
        #expect(model.textAfterCaret == "3")
    }

    @Test("The ON key stops a long evaluation with ERR:BREAK", .timeLimit(.minutes(1)))
    func onKeyBreaks() async throws {
        let model = model()
        model.setEntryText(endless)
        model.submit()
        #expect(model.isEvaluating)

        // The main actor is free meanwhile: typing works, and writes that would be lost wait.
        model.setEntryText("1+1")
        model.submit()
        #expect(model.entryText == "1+1")
        model.setList(ListName.numberedNames[0], values: [1])
        #expect(model.lists.isEmpty)

        try await Task.sleep(for: .milliseconds(50))
        model.press(try #require(KeypadLayout.keys.first { $0.id == "on" }))
        await model.evaluation?.value
        #expect(model.entries.map(\.display) == ["ERR:BREAK"])
        #expect(!model.isEvaluating)

        await enter("1+1", in: model)
        #expect(model.entries.last?.display == "2")
    }

    @Test("The deepest lines the parser accepts evaluate without exhausting the stack")
    func deepestLines() async {
        let model = model()
        await enter("1" + String(repeating: "+1", count: ParserLimits.maximumDepth - 1), in: model)
        #expect(model.entries.last?.display == "1000")
        await enter(String(repeating: "abs(", count: ParserLimits.maximumNesting - 1) + "1", in: model)
        #expect(model.entries.last?.display == "1")
    }

    @Test("A failed save is reported, and clears once saving works again")
    func saveFailureIsSurfaced() async {
        let provider = FailingProvider()
        let model = model(provider: provider)
        provider.failsToSave = true
        await enter("1", in: model)
        #expect(model.storageNotice?.hasPrefix("Not saved") == true)
        provider.failsToSave = false
        await enter("2", in: model)
        #expect(model.storageNotice == nil)
    }

    @Test("An unreadable state.json is kept as .bad, without replacing an earlier backup")
    func unreadableDocumentIsBackedUp() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("state.json")

        for (contents, backup) in [("damaged", "state.json.bad"), (#"{"schemaVersion":999}"#, "state.json.bad2")] {
            try Data(contents.utf8).write(to: url)
            let model = model(provider: FileStorageProvider(url: url))
            #expect(model.storageNotice != nil)
            await enter("7→A", in: model)
            #expect(try String(contentsOf: folder.appendingPathComponent(backup), encoding: .utf8) == contents)
            #expect(try DocumentStore(provider: FileStorageProvider(url: url)).load().variables["A"] == Complex(7))
        }
        #expect(try String(contentsOf: folder.appendingPathComponent("state.json.bad"), encoding: .utf8) == "damaged")
        #expect(model(provider: FileStorageProvider(url: url)).storageNotice == nil)
    }

    @Test("A document that can be neither read nor backed up is never overwritten")
    func unmovableDocumentIsLeftAlone() async {
        let provider = FailingProvider(data: Data("damaged".utf8))
        let model = model(provider: provider)
        #expect(model.storageNotice != nil)
        await enter("1", in: model)
        #expect(provider.data == Data("damaged".utf8))
    }
}

/// A provider whose backup always fails and whose saves fail on request. Used only from the main
/// actor, one call at a time.
private final class FailingProvider: StorageProvider, @unchecked Sendable {
    var data: Data?
    var failsToSave = false

    init(data: Data? = nil) { self.data = data }

    func loadDocumentData() throws -> Data? { data }
    func saveDocumentData(_ data: Data) throws {
        if failsToSave { throw CocoaError(.fileWriteOutOfSpace) }
        self.data = data
    }
    func setAsideUnreadableDocument() throws { throw CocoaError(.fileWriteNoPermission) }
}

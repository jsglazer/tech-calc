import Foundation

/// The only way TechCalcCore touches persistence.
///
/// The core performs no file I/O and reads no user defaults: it hands bytes to a conformer and
/// takes bytes back. The default conformer in tests is in-memory; the app shells supply a
/// file-backed one.
public protocol StorageProvider: AnyObject, Sendable {
    /// The stored document bytes, or `nil` when nothing has been saved yet.
    func loadDocumentData() throws -> Data?
    /// Replaces the stored bytes. Conformers that touch a filesystem must write atomically.
    func saveDocumentData(_ data: Data) throws
    /// Moves a document that could not be read out of the way, so the next save does not replace
    /// the only copy of it. Does nothing when there is no document.
    func setAsideUnreadableDocument() throws
}

/// The default provider: keeps the document in memory, so tests never touch a disk.
public final class InMemoryStorageProvider: StorageProvider, @unchecked Sendable {
    private let lock = NSLock()
    private var storedData: Data?
    private var setAsideData: [Data] = []

    public init(initialData: Data? = nil) {
        self.storedData = initialData
    }

    public func loadDocumentData() throws -> Data? {
        lock.lock()
        defer { lock.unlock() }
        return storedData
    }

    public func saveDocumentData(_ data: Data) throws {
        lock.lock()
        defer { lock.unlock() }
        storedData = data
    }

    public func setAsideUnreadableDocument() throws {
        lock.lock()
        defer { lock.unlock() }
        guard let data = storedData else { return }
        setAsideData.append(data)
        storedData = nil
    }

    /// The documents set aside so far, oldest first.
    public var unreadableDocuments: [Data] {
        lock.lock()
        defer { lock.unlock() }
        return setAsideData
    }
}

/// The single versioned persisted document — `state.json`.
public struct CalculatorDocument: Equatable, Sendable, Codable {
    /// Bumped whenever the on-disk shape changes; older documents are migrated on read.
    ///
    /// Version 2 adds the `FINANCE ▸ TVM Solver` fields. A version 1 document has none, so it
    /// migrates by taking the defaults — the solver screen opens on a fresh scenario rather than
    /// failing the load.
    public static let currentSchemaVersion = 2

    public var schemaVersion: Int
    public var mode: CalculatorMode
    /// `A`-`Z` and `θ`, keyed by their single-character name.
    public var variables: [String: Complex]
    public var ans: TIValueSnapshot
    /// `L1`-`L6` and named lists.
    public var lists: [String: TIList]
    /// `[A]`-`[J]`.
    public var matrices: [String: TIMatrix]
    public var history: HistoryLog
    /// The TVM solver's fields. Solver *inputs* are a document — a screen the user fills in and
    /// comes back to — where the statistics results, which are computed rather than entered, stay
    /// session-only. That is the developer's resolution of the fork D28 left open.
    public var finance: FinanceVariables

    public init(
        schemaVersion: Int = CalculatorDocument.currentSchemaVersion,
        mode: CalculatorMode = .default,
        variables: [String: Complex] = [:],
        ans: TIValueSnapshot = .real(0),
        lists: [String: TIList] = [:],
        matrices: [String: TIMatrix] = [:],
        history: HistoryLog = HistoryLog(),
        finance: FinanceVariables = FinanceVariables()
    ) {
        self.schemaVersion = schemaVersion
        self.mode = mode
        self.variables = variables
        self.ans = ans
        self.lists = lists
        self.matrices = matrices
        self.history = history
        self.finance = finance
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, mode, variables, ans, lists, matrices, history, finance
    }

    /// Decoding tolerates absent optional sections so a document written by an earlier build
    /// still opens; an unknown *newer* version is refused rather than silently misread.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let version = try container.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        guard version <= Self.currentSchemaVersion else {
            throw TIError.unsupportedSchemaVersion(version)
        }
        self.schemaVersion = Self.currentSchemaVersion
        self.mode = try container.decodeIfPresent(CalculatorMode.self, forKey: .mode) ?? .default
        self.variables = try container.decodeIfPresent([String: Complex].self, forKey: .variables) ?? [:]
        self.ans = try container.decodeIfPresent(TIValueSnapshot.self, forKey: .ans) ?? .real(0)
        self.lists = try container.decodeIfPresent([String: TIList].self, forKey: .lists) ?? [:]
        self.matrices = try container.decodeIfPresent([String: TIMatrix].self, forKey: .matrices) ?? [:]
        self.history = try container.decodeIfPresent(HistoryLog.self, forKey: .history) ?? HistoryLog()
        // Absent in a version 1 document: migrate-on-read gives it the solver's own defaults.
        self.finance = try container.decodeIfPresent(FinanceVariables.self, forKey: .finance)
            ?? FinanceVariables()
    }
}

/// Reads and writes `CalculatorDocument` through an injected provider.
public struct DocumentStore: Sendable {
    private let provider: StorageProvider

    public init(provider: StorageProvider) {
        self.provider = provider
    }

    public static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        // Sorted keys keep the bytes identical across runs, so a roundtrip test can compare data.
        encoder.outputFormatting = [.sortedKeys]
        // The evaluator refuses a non-finite number, but the editors write values directly. By
        // default one such value makes the encoder reject the whole document.
        encoder.nonConformingFloatEncodingStrategy = .convertToString(
            positiveInfinity: positiveInfinityText, negativeInfinity: negativeInfinityText, nan: nanText
        )
        return encoder
    }

    public static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.nonConformingFloatDecodingStrategy = .convertFromString(
            positiveInfinity: positiveInfinityText, negativeInfinity: negativeInfinityText, nan: nanText
        )
        return decoder
    }

    private static let positiveInfinityText = "Infinity"
    private static let negativeInfinityText = "-Infinity"
    private static let nanText = "NaN"

    public func setAsideUnreadableDocument() throws {
        try provider.setAsideUnreadableDocument()
    }

    /// The stored document, migrated on read; a fresh document when nothing is stored yet.
    public func load() throws -> CalculatorDocument {
        guard let data = try provider.loadDocumentData(), !data.isEmpty else {
            return CalculatorDocument()
        }
        do {
            return try Self.makeDecoder().decode(CalculatorDocument.self, from: data)
        } catch let error as TIError {
            throw error
        } catch {
            throw TIError.dataType
        }
    }

    public func save(_ document: CalculatorDocument) throws {
        var stamped = document
        stamped.schemaVersion = CalculatorDocument.currentSchemaVersion
        try provider.saveDocumentData(try Self.makeEncoder().encode(stamped))
    }
}

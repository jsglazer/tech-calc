import Foundation
import Testing
@testable import TechCalcCore

/// One test per finding of the 2026-11-11 audit (Update003), plus the neighbouring crashes found
/// while fixing them. The storage and threading findings are in `TechCalcUITests`.
@Suite("Audit regressions")
struct AuditRegressionTests {

    // MARK: - High

    @Test("Large values that used to trap in a Double-to-Int conversion raise a TI error")
    func largeValuesDoNotTrap() {
        expectTIError("(-8)^(1E-20)", .nonrealAnswer)
        expectTIError("seq(X,X,0,1E99)", .invalidDimension)
        expectTIError("seq(X,X,1,1000)", .invalidDimension)
        expectTIError("npv(10,0,{1,2},{1E99,1})", .invalidDimension)
        expectTIError("npv(10,0,{1,2},{1,9E18})", .invalidDimension)
        expectTIError("irr(-5,{1,2},{1E99,1})", .invalidDimension)
        expectTIError("dbd(1E20,1.0120)", .domain)
    }

    @Test("seq( still reaches the full list length")
    func longestSequence() throws {
        #expect(try Fixture.list("seq(X,X,1,999)").count == 999)
    }

    @Test("Reshaping a matrix to impossible dimensions is ERR:INVALID DIM, not a trap")
    func impossibleMatrixDimensions() {
        for dimensions in ["{1E14,1E14}", "{-1,2}", "{0,2}", "{100,1}"] {
            var calculator = Fixture.calculator()
            calculator.enter("[[1,2][3,4]]→[A]")
            #expect(calculator.enter(dimensions + "→dim([A])").errorName == TIError.invalidDimension.tiName)
        }
    }

    @Test("lcm( overflows with an error instead of trapping")
    func lcmOverflow() throws {
        expectTIError("lcm(999999999999989,999999999999947)", .overflow)
        #expect(try Fixture.real("lcm(1000000,999999)") == 999_999_000_000)
        #expect(try Fixture.real("lcm(-4,6)") == 12)
        #expect(try Fixture.real("lcm(0,0)") == 0)
    }

    @Test("A document survives an overflow, and even a non-finite value written by an editor")
    func nonFiniteValuesDoNotBlockSaving() throws {
        var calculator = Fixture.calculator()
        calculator.enter("171!")
        calculator.enter("5→A")
        calculator.lists[Fixture.listName(1)] = TIList(reals: [.infinity, -.infinity, .nan, 1])
        let store = DocumentStore(provider: InMemoryStorageProvider())
        try calculator.save(to: store)

        let restored = try Calculator.loaded(from: store, random: SeededRandomSource(seed: 1))
        #expect(restored.context.variables["A"] == Complex(5))
        let values = restored.context.list(Fixture.listName(1)).values.map(\.re)
        #expect(values[0] == .infinity && values[1] == -.infinity && values[2].isNaN && values[3] == 1)
    }

    // MARK: - Medium

    @Test("nPr and nCr stop as soon as they overflow", .timeLimit(.minutes(1)))
    func boundedCounting() throws {
        expectTIError("999999999999999 nPr 999999999999999", .overflow)
        expectTIError("999999999999999 nCr 499999999999999", .overflow)
        expectTIError("1000 nCr 500", .overflow)
        #expect(try Fixture.real("200 nCr 199") == 200)
        #expect(try Fixture.real("999999999999 nCr 999999999998") == 999_999_999_999)
        #expect(try Fixture.real("52 nCr 5") == 2_598_960)
        #expect(try Fixture.real("5 nCr 0") == 1)
        #expect(try Fixture.real("10 nPr 3") == 720)
    }

    @Test("binomcdf( caps its trials and agrees with the term-by-term sum", .timeLimit(.minutes(1)))
    func boundedBinomialCDF() throws {
        expectTIError("binomcdf(1E9,.5,5E8)", .domain)
        // Symmetric: P(X ≤ n/2) is one half plus half the central term.
        let centre = try Distributions.binomialPDF(trials: 1_000_000, probability: 0.5, successes: 500_000)
        let half = try Distributions.binomialCDF(trials: 1_000_000, probability: 0.5, successes: 500_000)
        expectClose(half, 0.5 + centre / 2, tolerance: 1e-7)

        for (n, p) in [(1, 0.5), (20, 0.3), (50, 0.01), (50, 0.99), (400, 0.5)] {
            var direct = 0.0
            for k in 0..<n {
                direct += try Distributions.binomialPDF(trials: n, probability: p, successes: k)
                expectClose(try Distributions.binomialCDF(trials: n, probability: p, successes: k), direct,
                            tolerance: 1e-12)
            }
        }
        #expect(try Fixture.real("binomcdf(10,0,3)") == 1)
        #expect(try Fixture.real("binomcdf(10,1,3)") == 0)
    }

    @Test("Literals and results at 1E100 or beyond are ERR:OVERFLOW")
    func overflow() throws {
        for source in ["1E100", "-1E100", "1E400", "1E99*10", "1E99*1E99", "171!", "70!", "e^(1000)",
                       "1E99*1E99/1E99", "{1,1E99}*10", "[[1E99]]*10", "(1E99+i)*10"] {
            expectTIError(source, .overflow)
        }
        #expect(Fixture.display("9.99E99") == "9.99E99")
        #expect(Fixture.display("69!") == "1.711224524E98")
        #expect(try Fixture.real("e^(-1000)") == 0)
    }

    @Test("An overflowing store leaves the variable and Ans alone")
    func overflowStoresNothing() {
        var calculator = Fixture.calculator()
        calculator.enter("5→A")
        #expect(calculator.enter("1E99*1E99→A").errorName == "ERR:OVERFLOW")
        #expect(calculator.context.variables["A"] == Complex(5))
        #expect(calculator.context.ans == .real(5))
    }

    @Test("A statistic the data does not determine is ERR:UNDEFINED")
    func undeterminedStatistic() {
        var calculator = Fixture.calculator()
        calculator.enter("1-Var Stats({5})")
        #expect(calculator.enter("Sx").errorName == TIError.undefined.tiName)
    }

    @Test("A cancelled evaluation stops with ERR:BREAK and changes nothing")
    func cancellation() {
        var calculator = Fixture.calculator()
        let cancellation = EvaluationCancellation()
        cancellation.cancel()
        #expect(calculator.enter("5→A", cancellation: cancellation).errorName == "ERR:BREAK")
        #expect(calculator.context.variables.isEmpty)
    }

    @Test("A matrix power takes time in the exponent's bits, not its value", .timeLimit(.minutes(1)))
    func matrixPower() throws {
        #expect(try Fixture.matrixRows("[[1,1][0,1]]^1000000000000") == [[1, 1e12], [0, 1]])
        #expect(try Fixture.matrixRows("[[1,1][1,0]]^10") == [[89, 55], [55, 34]])
        #expect(try Fixture.matrixRows("[[2,1][1,1]]^0") == [[1, 0], [0, 1]])
    }

    // MARK: - Low

    @Test("Powers of ten display with a one-digit mantissa")
    func powersOfTen() {
        #expect(Fixture.display("1E11") == "1E11")
        #expect(Fixture.display("1E21") == "1E21")
        #expect(Fixture.display("1E-11") == "1E-11")
        #expect(Fixture.display("99999999999") == "1E11")
        let scientific = DisplayFormatter(mode: CalculatorMode(notation: .scientific))
        let engineering = DisplayFormatter(mode: CalculatorMode(notation: .engineering))
        for exponent in -99...99 {
            let value = Double("1E\(exponent)")!
            #expect(scientific.string(forReal: value) == "1E\(exponent)")
            #expect(scientific.string(forReal: -value) == "-1E\(exponent)")
            let remainder = ((exponent % 3) + 3) % 3
            #expect(engineering.string(forReal: value) == "\(["1", "10", "100"][remainder])E\(exponent - remainder)")
        }
    }

    @Test("A mantissa that rounds up to ten at fixed decimals moves the exponent")
    func fixedDecimalRounding() {
        let scientific = DisplayFormatter(mode: CalculatorMode(notation: .scientific, decimals: .fixed(2)))
        #expect(scientific.string(forReal: 9.999) == "1.00E1")
        let engineering = DisplayFormatter(mode: CalculatorMode(notation: .engineering, decimals: .fixed(1)))
        #expect(engineering.string(forReal: 999.99) == "1.0E3")
    }

    /// Runs `work` with room for an unoptimized build, whose frames are several times larger than
    /// a release build's; a pooled test thread has only 512 KB.
    private func onLargeStack<Result: Sendable>(_ work: @escaping @Sendable () -> Result) async -> Result {
        await withCheckedContinuation { continuation in
            let thread = Thread { continuation.resume(returning: work()) }
            thread.stackSize = 16 << 20
            thread.start()
        }
    }

    @Test("Deep nesting is ERR:MEMORY, not a stack overflow")
    func nestingLimit() async {
        await onLargeStack {
            let many = 5_000
            for opener in ["(", "-", "{", "sin(", "2^"] {
                expectTIError(String(repeating: opener, count: many) + "1", .memory)
            }
            // These nest nothing while parsing but still build a tree one level deeper per step.
            expectTIError("1" + String(repeating: "+1", count: many), .memory)
            expectTIError("1" + String(repeating: "²", count: many), .memory)
            #expect((try? Fixture.real(String(repeating: "(", count: 200) + "1")) == 1)
        }
    }

    @Test("The deepest accepted lines serialize, and the pane shows them as text")
    func deepestAcceptedLines() async {
        await onLargeStack {
            let sum = "1" + String(repeating: "+1", count: ParserLimits.maximumDepth - 1)
            let nested = String(repeating: "abs(", count: ParserLimits.maximumNesting - 1) + "1"
            #expect((try? Parser.parse(sum))?.depth == ParserLimits.maximumDepth)
            #expect((try? Parser.parse(nested))?.depth == ParserLimits.maximumNesting)
            for line in [sum, nested] {
                #expect(LaTeXSerializer.latex(forInput: line) != nil)
                #expect(TypesetBuilder().node(forInput: line) == nil)
            }
            #expect(TypesetBuilder().node(forInput: "1+2*abs(3)") != nil)
        }
    }

    @Test("A stored matrix or list that breaks its own invariant is refused on load")
    func damagedContainers() {
        let matrix = Data(#"{"rows":2,"columns":2,"values":[]}"#.utf8)
        #expect(throws: TIError.invalidDimension) { try JSONDecoder().decode(TIMatrix.self, from: matrix) }
        let document = Data(#"{"schemaVersion":2,"matrices":{"[A]":{"rows":2,"columns":2,"values":[]}}}"#.utf8)
        let store = DocumentStore(provider: InMemoryStorageProvider(initialData: document))
        #expect(throws: TIError.self) { try store.load() }

        let tooLong = TIList(repeating: .one, count: TILimits.maxListLength + 1)
        #expect(throws: TIError.invalidDimension) {
            try JSONDecoder().decode(TIList.self, from: try JSONEncoder().encode(tooLong))
        }
    }

    @Test("Cancellation residue is zero; a genuinely small result is not")
    func residueSnapping() throws {
        for source in ["sin(π)", "cos(π/2)", "tan(π)", "sin(1000π)", "√(2)²-2", ".1+.2-.3", "P▸Ry(1,π)"] {
            #expect(Fixture.display(source) == "0", "\(source)")
        }
        #expect(Fixture.display("{√(2)²}-2") == "{0}")
        #expect(Fixture.display("[[√(2)²]]-[[2]]") == "[[0]]")
        #expect(Fixture.display("e^(iπ)") == "-1")

        #expect(try Fixture.real("sin(1E-20)") == 1e-20)
        #expect(Fixture.display("1+1E-13-1") != "0")
        #expect(try Fixture.real("1E-50-2E-50") == -1e-50)
        // Whole numbers subtract exactly, however close together they are.
        #expect(try Fixture.real("999999999999999-999999999999998") == 1)
    }

    @Test("A second decimal point is ERR:SYNTAX")
    func secondDecimalPoint() throws {
        for source in ["1.2.3", "1..2", ".5.5", "1.2.", "1E5.3"] {
            expectTIError(source, .syntax)
        }
        #expect(try Fixture.real("1.5+.5") == 2)
        #expect(try Fixture.real("5.") == 5)
    }

    @Test("A negative base takes any rational exponent with an odd denominator")
    func negativeBaseRationalExponent() throws {
        expectClose(try Fixture.real("(-2)^(2/3)"), 1.5874010519682)
        expectClose(try Fixture.real("(-8)^(5/3)"), -32)
        expectClose(try Fixture.real("(-8)^(-2/3)"), 0.25)
        expectClose(try Fixture.real("(-8)^(1/3)"), -2)
        expectClose(try Fixture.real("(-32)^.4"), 4)
        expectClose(try Fixture.real("(-1)^(1/10001)"), -1)
        expectTIError("(-2)^(1/2)", .nonrealAnswer)
        expectTIError("(-2)^(3/4)", .nonrealAnswer)
        expectTIError("(-2)^.3333333333", .nonrealAnswer)
    }
}

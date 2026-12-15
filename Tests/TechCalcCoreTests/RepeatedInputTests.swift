import Testing
@testable import TechCalcCore

@Suite("Repeating the last calculation")
struct RepeatedInputTests {

    @Test("The last operation is applied to the answer", arguments: [
        ("2+2", "Ans+2"),
        ("10-2-3", "Ans-3"),
        ("2+3*4", "Ans+3*4"),
        ("2*3+4", "Ans+4"),
        ("2^3^2", "Ans^3^2"),
        ("(1+2)*(3+4", "Ans*(3+4"),
        ("2 + sin(1+2)", "Ans+ sin(1+2)"),
        ("-3+2", "Ans+2"),
        ("2X", "Ans*X"),
        ("2(3+4)", "Ans*(3+4)"),
        ("1/3+1/3▸Frac", "Ans+1/3▸Frac")
    ])
    func appliesLastOperation(input: String, expected: String) {
        #expect(Parser.repeatedInput(for: input) == expected)
    }

    @Test("Anything else is run again unchanged", arguments: [
        "Ans+2", "5-Ans", "5", "(2+2)", "sin(1+2)", "-3^2", "3²", "1+X→X", "1+2→L1(1+1)", "2+2=4", "2+"
    ])
    func runsAgain(input: String) {
        #expect(Parser.repeatedInput(for: input) == input)
    }

    @Test("A failed line is retried rather than applied to an older answer")
    func errorIsRetried() {
        var calculator = Calculator(random: SeededRandomSource(seed: 1))
        #expect(calculator.repeatedInput == nil)
        calculator.enter("7")
        calculator.enter("1/0")
        #expect(calculator.repeatedInput == "1/0")
    }
}

import Foundation

/// The numeric range and precision rules the whole evaluator shares.
public enum TIRange {
    /// The TI's largest number is 9.999…E99; a literal or a result at or past this is
    /// `ERR:OVERFLOW`.
    public static let overflowMagnitude = 1e100

    /// How close to zero, relative to its operands, a sum has to land to count as cancellation
    /// residue. The TI keeps 14 digits, so this sits just under the smallest difference it can
    /// resolve at 1: `1+1E-13-1` survives, `√(2)²-2` does not.
    static let cancellationTolerance = 5e-14

    /// The same idea for sine, cosine and tangent, in multiples of the argument's own rounding
    /// error. It is much tighter than the sum's bar so a small but real sine of a large argument
    /// is kept.
    static let trigonometricTolerance = 8 * Double.ulpOfOne

    /// Below this magnitude every whole number is an exact `Double`, so whole-number sums carry no
    /// residue to remove.
    private static let exactIntegerLimit = 9_007_199_254_740_992.0

    static func isRepresentable(_ value: Double) -> Bool {
        // Written so that NaN, which fails every comparison, is rejected too.
        Swift.abs(value) < overflowMagnitude
    }

    static func isRepresentable(_ value: Complex) -> Bool {
        isRepresentable(value.re) && isRepresentable(value.im)
    }

    /// Passes a value through, or throws `ERR:OVERFLOW` when any number in it is out of range.
    static func check(_ value: TIValue) throws {
        let isInRange = switch value {
        case .real(let x): isRepresentable(x)
        case .complex(let z): isRepresentable(z)
        case .list(let list): list.values.allSatisfy { isRepresentable($0) }
        case .matrix(let matrix): matrix.values.allSatisfy { isRepresentable($0) }
        case .string: true
        }
        guard isInRange else { throw TIError.overflow }
    }

    /// `a + b`, with a residue left by cancellation replaced by zero.
    static func sum(_ a: Double, _ b: Double) -> Double {
        let total = a + b
        guard total != 0, Swift.abs(total) < cancellationTolerance * Swift.max(Swift.abs(a), Swift.abs(b)) else {
            return total
        }
        let isExact = a == a.rounded() && b == b.rounded()
            && Swift.abs(a) <= exactIntegerLimit && Swift.abs(b) <= exactIntegerLimit
        return isExact ? total : 0
    }

    static func sum(_ a: Complex, _ b: Complex) -> Complex {
        Complex(sum(a.re, b.re), sum(a.im, b.im))
    }

    static func sin(_ x: Double) -> Double { withoutResidue(Foundation.sin(x), argument: x) }
    static func cos(_ x: Double) -> Double { withoutResidue(Foundation.cos(x), argument: x) }
    static func tan(_ x: Double) -> Double { withoutResidue(Foundation.tan(x), argument: x) }

    /// `sin(π)` is 1.2E-16 only because `π` was rounded. Comparing with the argument rather than
    /// with a fixed bar keeps `sin(1E-20)` at 1E-20.
    private static func withoutResidue(_ value: Double, argument: Double) -> Double {
        Swift.abs(value) < trigonometricTolerance * Swift.abs(argument) ? 0 : value
    }
}

extension Double {
    /// The only way a computed `Double` becomes an `Int` in a throwing path: the plain `Int`
    /// initializer traps on a value that is out of range, and typed input reaches these sites.
    func checkedInteger(orThrow error: TIError = .domain) throws -> Int {
        guard let integer = Int(exactly: self) else { throw error }
        return integer
    }
}

/// Lets another thread stop an evaluation, as the hardware's ON key does.
///
/// The evaluator polls it at every expression node, which covers the bodies `fnInt(`, `Σ(` and
/// `seq(` sample, and once per draw when filling a random list.
public final class EvaluationCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    public init() {}

    public func cancel() {
        lock.lock()
        defer { lock.unlock() }
        cancelled = true
    }

    public var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    func check() throws {
        if isCancelled { throw TIError.breakKey }
    }
}

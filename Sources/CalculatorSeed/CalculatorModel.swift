// SPDX-License-Identifier: Apache-2.0
import Foundation
import Combine
import os

// The calculator's engine and saved state. Plain values and pure functions, no UI.
//
// Saved-state rules (keep both when editing this file):
//   1. Unknown fields in the saved file are ignored.
//   2. Missing fields get defaults.
// So a new field means: add the property, give it a default, and read it with `field(_:)` in `init(from:)`.

enum Operation: String, Codable {
    case add, subtract, multiply, divide

    var symbol: String {
        switch self {
        case .add: "+"
        case .subtract: "−"
        case .multiply: "×"
        case .divide: "÷"
        }
    }
    var spokenName: String {
        switch self {
        case .add: "Plus"
        case .subtract: "Minus"
        case .multiply: "Times"
        case .divide: "Divided by"
        }
    }

    /// A sum or difference smaller than this fraction of its larger operand is rounding residue, not a result.
    /// Decimal keeps 38 digits and the screen shows 15, so anything under 1e-30 of the operands is leftover from
    /// earlier divisions ("100 ÷ 3 × 3 − 100" is -1e-36, not a real difference). Real small differences are far
    /// above it: "1.00000000000001 − 1" is 1e-14 of its operand.
    static let negligibleFraction = 1e-30

    /// Nil when the result is not a number or is out of range (division by zero, overflow). See `Calculator.bounded`.
    func apply(_ a: Decimal, _ b: Decimal) -> Decimal? {
        switch self {
        case .add: return Calculator.bounded(settle(a + b, a, b))
        case .subtract: return Calculator.bounded(settle(a - b, a, b))
        case .multiply:
            guard a != 0, b != 0 else { return 0 }
            return sized(Calculator.approx(a) * Calculator.approx(b)) { a * b }
        case .divide:
            guard b != 0 else { return nil }
            guard a != 0 else { return 0 }
            return sized(Calculator.approx(a) / Calculator.approx(b)) { a / b }
        }
    }

    private func settle(_ sum: Decimal, _ a: Decimal, _ b: Decimal) -> Decimal {
        sum.isFinite && abs(Calculator.approx(sum)) < max(abs(Calculator.approx(a)), abs(Calculator.approx(b))) * Self.negligibleFraction
            ? 0 : sum
    }

    /// Foundation's Decimal wraps its exponent instead of failing when a product or quotient leaves its range
    /// (1e-90 × 1e-90 comes back as 1e76), so the size is judged from a Double estimate first. Outside the limits
    /// the answer is Error or 0 without computing; inside, the exact result is in range and `bounded` has the last word.
    private func sized(_ estimate: Double, _ exact: () -> Decimal) -> Decimal? {
        let size = abs(estimate), slack = 100.0   // slack: the estimate may be off by a hair at the limits
        if size >= Calculator.limitEstimate * slack { return nil }
        if size < 1 / (Calculator.limitEstimate * slack) { return 0 }
        return Calculator.bounded(exact())
    }
}

struct TapeEntry: Codable, Equatable, Identifiable {
    private static let fields = ["expression", "result"]
    var expression: String
    var result: String
    /// Fields a newer version saved that this one doesn't know.
    var unknown: [String: JSONValue] = [:]
    var id: String { "\(expression)=\(result)" }

    init(expression: String, result: String) {
        self.expression = expression
        self.result = result
    }
    /// Throws unless both fields are present, so the tape drops entries it can't show.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        expression = try c.decode(String.self, forKey: AnyKey("expression"))
        result = try c.decode(String.self, forKey: AnyKey("result"))
        unknown = decoder.unknownFields(excluding: Self.fields)
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: AnyKey.self)
        try c.encode(expression, forKey: AnyKey("expression"))
        try c.encode(result, forKey: AnyKey("result"))
        try c.encodeUnknown(unknown, excluding: Self.fields)
    }
}

/// Everything the calculator remembers. Numbers are kept as strings at full precision, so saving is exact;
/// `shown(_:)` rounds them for the screen and the tape only.
struct Calculator: Codable, Equatable {
    static let maxDigits = 15
    static let maxTape = 200
    /// Numbers below this magnitude (10^-6) or from 10^maxDigits up are shown in exponent form.
    static let smallestPlainExponent = -6
    private static let fields = ["entry", "accumulator", "pending", "lastOperation", "lastOperand",
                                 "replacesOnType", "hasOperand", "isError", "tape"]

    /// What is on the display, as typed or computed.
    var entry = "0"
    var accumulator: String?
    var pending: Operation?
    /// Remembered for repeated equals ("2 + 3 = = =").
    var lastOperation: Operation?
    var lastOperand: String?
    /// The next digit starts a fresh number instead of extending the entry.
    var replacesOnType = false
    /// The entry is a typed operand for `pending`, so the next operator evaluates first.
    var hasOperand = false
    var isError = false
    var tape: [TapeEntry] = []
    /// Fields a newer version saved that this one doesn't know.
    var unknown: [String: JSONValue] = [:]

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        func field<T: Decodable>(_ name: String) -> T? { (try? c.decodeIfPresent(T.self, forKey: AnyKey(name))) ?? nil }
        func number(_ name: String) -> String? { (field(name) as String?).flatMap(Self.sanitized) }
        entry = number("entry") ?? "0"
        accumulator = number("accumulator")
        pending = field("pending")
        lastOperation = field("lastOperation")
        lastOperand = number("lastOperand")
        replacesOnType = field("replacesOnType") ?? false
        hasOperand = field("hasOperand") ?? false
        isError = field("isError") ?? false
        tape = Array(Self.lossyTape(c).suffix(Self.maxTape))
        unknown = decoder.unknownFields(excluding: Self.fields)
        // A pending operation without its left side can't be completed.
        if pending != nil && accumulator == nil { pending = nil }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: AnyKey.self)
        try c.encode(entry, forKey: AnyKey("entry"))
        try c.encodeIfPresent(accumulator, forKey: AnyKey("accumulator"))
        try c.encodeIfPresent(pending, forKey: AnyKey("pending"))
        try c.encodeIfPresent(lastOperation, forKey: AnyKey("lastOperation"))
        try c.encodeIfPresent(lastOperand, forKey: AnyKey("lastOperand"))
        try c.encode(replacesOnType, forKey: AnyKey("replacesOnType"))
        try c.encode(hasOperand, forKey: AnyKey("hasOperand"))
        try c.encode(isError, forKey: AnyKey("isError"))
        try c.encode(tape, forKey: AnyKey("tape"))
        try c.encodeUnknown(unknown, excluding: Self.fields)
    }

    /// The tape's good entries; a bad element is skipped without losing the rest.
    private static func lossyTape(_ c: KeyedDecodingContainer<AnyKey>) -> [TapeEntry] {
        guard var list = try? c.nestedUnkeyedContainer(forKey: AnyKey("tape")) else { return [] }
        var entries: [TapeEntry] = []
        while !list.isAtEnd {
            if let entry = try? list.decode(TapeEntry.self) { entries.append(entry) }
            else { _ = try? list.decode(JSONValue.self) }   // step past the bad element
        }
        return entries
    }

    // MARK: Numbers

    private static let posix = Locale(identifier: "en_US_POSIX")
    private var entryValue: Decimal { Self.value(entry) }
    private static func value(_ s: String?) -> Decimal { s.flatMap { Decimal(string: $0, locale: posix) } ?? 0 }

    /// A number as it is stored: full precision.
    static func plain(_ d: Decimal) -> String { d == 0 ? "0" : "\(d)" }

    private static func power(_ exponent: Int) -> Decimal { Decimal(sign: .plus, exponent: exponent, significand: 1) }

    /// The one place the size limit lives. Every result, and every number read from disk, goes through it, so the
    /// formatting below only ever sees values whose powers of ten are within Decimal's range.
    /// Nil for NaN and for |d| ≥ 1e100 (shown as Error); a nonzero |d| below 1e-100 becomes 0.
    static let limitEstimate = 1e100
    static func approx(_ d: Decimal) -> Double { NSDecimalNumber(decimal: d).doubleValue }
    static let largestMagnitude = power(100)
    static let smallestMagnitude = power(-100)
    static func bounded(_ d: Decimal) -> Decimal? {
        guard d.isFinite, abs(d) < largestMagnitude else { return nil }
        return d != 0 && abs(d) < smallestMagnitude ? 0 : d
    }

    /// A saved number if it is readable and in range; nil otherwise. Typed text like "-0" or "5." is kept as is.
    private static func sanitized(_ s: String) -> String? {
        guard let d = Decimal(string: s, locale: posix), let kept = bounded(d) else { return nil }
        return kept == d ? s : plain(kept)
    }

    /// floor(log10 |d|) for 1e-100 ≤ |d| < 1e100: the Double estimate is off by at most one, fixed in one step each way.
    private static func magnitude(_ d: Decimal) -> Int {
        let a = abs(d)
        var m = Int(floor(log10(NSDecimalNumber(decimal: a).doubleValue)))
        if power(m) > a { m -= 1 }
        if power(m + 1) <= a { m += 1 }
        return m
    }

    /// A number as the screen and tape show it: rounded to `maxDigits` significant digits, in exponent form when
    /// it is too large or small to read plainly. Never used for further maths. Ends for every Decimal.
    static func shown(_ d: Decimal) -> String {
        guard let d = bounded(d) else { return "Error" }
        guard d != 0 else { return "0" }
        var input = d, rounded = Decimal()
        NSDecimalRound(&rounded, &input, maxDigits - 1 - magnitude(d), .plain)
        let m = magnitude(rounded)
        guard m >= maxDigits || m < smallestPlainExponent else { return "\(rounded)" }
        return "\(rounded / power(m))e\(m)"
    }
    static func shown(_ stored: String) -> String { shown(value(stored)) }

    // MARK: Keys (each returns the next state)

    func entering(digit: Int) -> Calculator {
        var next = isError ? fresh() : self
        if next.replacesOnType {
            next.entry = String(digit)
        } else if next.entry == "0" || next.entry == "-0" {
            next.entry = (next.entry.hasPrefix("-") ? "-" : "") + String(digit)   // keeps a pending minus
        } else if next.entry.filter(\.isNumber).count < Self.maxDigits {
            next.entry += String(digit)
        }
        next.replacesOnType = false
        next.hasOperand = true
        return next
    }

    func enteringDot() -> Calculator {
        var next = isError ? fresh() : self
        if next.replacesOnType { next.entry = "0." }
        else if !next.entry.contains(".") { next.entry += "." }
        next.replacesOnType = false
        next.hasOperand = true
        return next
    }

    func choosing(_ op: Operation) -> Calculator {
        guard !isError else { return self }
        var next = self
        if let pending, let acc = accumulator, hasOperand {
            guard let result = pending.apply(Self.value(acc), entryValue) else { return failed() }
            next.accumulator = Self.plain(result)
            next.entry = Self.plain(result)
        } else if pending == nil {
            next.accumulator = Self.plain(entryValue)
        } else {
            next.entry = accumulator ?? entry   // only the operator changes; drop an unused pending minus
        }
        next.pending = op
        next.replacesOnType = true
        next.hasOperand = false
        return next
    }

    func evaluated() -> Calculator {
        guard !isError else { return self }
        let lhs: Decimal, rhs: Decimal, op: Operation
        if let pending, let acc = accumulator {
            (lhs, rhs, op) = (Self.value(acc), entryValue, pending)
        } else if let lastOperation, let lastOperand {
            (lhs, rhs, op) = (entryValue, Self.value(lastOperand), lastOperation)
        } else {
            return self
        }
        guard let result = op.apply(lhs, rhs) else { return failed() }
        var next = self
        next.tape = Array((tape + [TapeEntry(expression: "\(Self.shown(lhs)) \(op.symbol) \(Self.shown(rhs))",
                                             result: Self.shown(result))]).suffix(Self.maxTape))
        next.entry = Self.plain(result)
        next.accumulator = nil
        next.pending = nil
        next.lastOperation = op
        next.lastOperand = Self.plain(rhs)
        next.replacesOnType = true
        next.hasOperand = false
        return next
    }

    /// With a pending + or −, "10 %" means 10% of the left side; otherwise it is divided by 100.
    func percented() -> Calculator {
        guard !isError else { return self }
        guard var v = Operation.divide.apply(entryValue, 100) else { return failed() }
        if let pending, let acc = accumulator, pending == .add || pending == .subtract {
            guard let of = Operation.multiply.apply(Self.value(acc), v) else { return failed() }
            v = of
        }
        var next = self
        next.entry = Self.plain(v)
        next.replacesOnType = true
        next.hasOperand = true
        return next
    }

    func negated() -> Calculator {
        guard !isError else { return self }
        var next = self
        if pending != nil && !hasOperand {
            // Signing the operand before typing it: "5 × ± 3". Show the minus as "-0" until digits arrive.
            next.entry = entry == "-0" ? "0" : "-0"
            next.replacesOnType = false
            return next
        }
        next.entry = entry.hasPrefix("-") ? String(entry.dropFirst()) : "-" + entry
        next.hasOperand = true
        return next
    }

    /// Clears the work in progress. The tape stays.
    func cleared() -> Calculator { fresh() }

    /// For keys that transform the number on screen. A nil result shows an error.
    func applying(_ transform: (Decimal) -> Decimal?) -> Calculator {
        guard !isError else { return self }
        guard let v = transform(entryValue).flatMap(Self.bounded) else { return failed() }
        var next = self
        next.entry = Self.plain(v)
        next.replacesOnType = true
        next.hasOperand = true
        return next
    }

    /// The one way to start over: empty work in progress, with the tape and any fields from newer versions kept.
    /// Every path that clears the calculator goes through it, so saved fields can't be dropped by one that forgets.
    private func fresh() -> Calculator {
        var next = Calculator()
        next.tape = tape
        next.unknown = unknown
        return next
    }

    private func failed() -> Calculator {
        var next = fresh()
        next.isError = true
        return next
    }

    // MARK: Display

    /// Computed values are rounded for display; what the person typed shows exactly as typed.
    var displayText: String { isError ? "Error" : Self.grouped(replacesOnType ? Self.shown(entry) : entry) }

    /// "12 +" above the display while an operation waits for its right side.
    var pendingText: String {
        guard let pending, let accumulator else { return "" }
        return "\(Self.grouped(Self.shown(accumulator))) \(pending.symbol)"
    }

    static func grouped(_ number: String, locale: Locale = .current) -> String {
        guard !number.contains("e") else { return number }   // exponent form has no digit groups
        let negative = number.hasPrefix("-")
        let parts = number.drop { $0 == "-" }.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false)
        let group = locale.groupingSeparator ?? ","
        let digits = String(parts[0])
        let head = digits.enumerated().map { i, ch in
            (digits.count - i) % 3 == 0 && i > 0 ? group + String(ch) : String(ch)
        }.joined()
        let tail = parts.count > 1 ? (locale.decimalSeparator ?? ".") + parts[1] : ""
        return (negative ? "-" : "") + head + tail
    }
}

private extension Decimal {
    var isFinite: Bool { !isNaN && !isInfinite }
}

/// Reads and writes the calculator's saved state.
struct StateStore {
    let url: URL
    private static let log = Logger(subsystem: "calculator", category: "state")

    /// The standard location: Application Support, created on demand.
    static var standard: StateStore {
        let dir = (try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                appropriateFor: nil, create: true)) ?? FileManager.default.temporaryDirectory
        return StateStore(url: dir.appendingPathComponent("calculator-state.json"))
    }

    /// A missing or unreadable file starts clean.
    func load() -> Calculator {
        guard let data = try? Data(contentsOf: url) else { return Calculator() }
        do { return try JSONDecoder().decode(Calculator.self, from: data) }
        catch {
            Self.log.error("saved state unreadable, starting clean: \(error.localizedDescription)")
            return Calculator()
        }
    }

    /// Synchronous and atomic: the host may kill the process right after a key press.
    func save(_ calculator: Calculator) {
        do {
            let data = try JSONEncoder().encode(calculator)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
        } catch {
            Self.log.error("could not save state: \(error.localizedDescription)")
        }
    }
}

/// What the views observe. Every key press is saved before it returns.
final class CalculatorModel: ObservableObject {
    @Published private(set) var calculator: Calculator
    private let store: StateStore

    init(store: StateStore = .standard) {
        self.store = store
        self.calculator = store.load()
    }

    func press(_ key: Key) {
        calculator = key.action(calculator)
        store.save(calculator)
    }
}

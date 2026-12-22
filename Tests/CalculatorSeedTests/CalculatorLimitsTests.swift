// SPDX-License-Identifier: Apache-2.0
import XCTest
@testable import CalculatorSeed

private func tap(_ s: String, from start: Calculator = Calculator()) -> Calculator {
    s.split(separator: " ").flatMap { tok -> [String] in
        tok.allSatisfy { $0.isNumber || $0 == "." } ? tok.map(String.init) : [String(tok)]
    }.reduce(start) { calc, label in
        guard let key = Keypad.all.first(where: { $0.label == label }) else {
            XCTFail("no key labelled \(label)"); return calc
        }
        return key.action(calc)
    }
}

/// Runs `work` off the test thread so a hang fails the test instead of freezing the suite.
private func finishes(within seconds: TimeInterval = 5, _ work: @escaping () -> Void) -> Bool {
    let done = DispatchSemaphore(value: 0)
    Thread.detachNewThread { work(); done.signal() }
    return done.wait(timeout: .now() + seconds) == .success
}

/// 10^m for m from -127 (Decimal's smallest) to about 165 (its largest), built without parsing.
private func pow10(_ m: Int) -> Decimal {
    if m > 127 { return Decimal(sign: .plus, exponent: 127, significand: 1) * Decimal(sign: .plus, exponent: m - 127, significand: 1) }
    return Decimal(sign: .plus, exponent: m, significand: 1)
}

final class CalculatorRangeTests: XCTestCase {
    func testFormattingEndsForEveryDecimal() {
        var values: [Decimal] = [.nan, .greatestFiniteMagnitude, .leastNonzeroMagnitude,
                                 -.greatestFiniteMagnitude, -.leastNonzeroMagnitude]
        for m in 90...165 { values += [pow10(m), -pow10(m), pow10(m) * 7] }
        for m in -127 ... -90 { values += [pow10(m), -pow10(m)] }
        let all = values
        var results: [String] = []
        let ok = finishes {
            results = all.map { Calculator.shown($0) }
        }
        XCTAssertTrue(ok, "Calculator.shown never returned")
        XCTAssertEqual(results.count, all.count)
    }

    func testSizesAcrossTheWholeRangeAreErrorsOrZero() {
        for m in 90...165 {
            for sign in [Decimal(1), Decimal(-1)] {
                let r = Operation.multiply.apply(sign * pow10(m), 1)
                if m >= 100 { XCTAssertNil(r, "1e\(m) should be an error") }
                else { XCTAssertNotNil(r, "1e\(m) is in range") }
            }
        }
        for m in -127 ... -90 {
            let x = pow10(m)
            let r = Operation.multiply.apply(x, 1)
            if m < -100 { XCTAssertEqual(r, 0, "1e\(m) should become 0") }
            else { XCTAssertEqual(r, x, "1e\(m) is in range") }
        }
        // Past Decimal's own floor: 1e-90 × 1e-90 is far below 1e-100.
        XCTAssertEqual(Operation.multiply.apply(pow10(-90), pow10(-90)), 0)
        XCTAssertEqual(Operation.divide.apply(pow10(-90), pow10(90)), 0)
        XCTAssertNil(Operation.divide.apply(pow10(90), pow10(-90)))
        XCTAssertNil(Operation.multiply.apply(pow10(90), pow10(90)))
        XCTAssertEqual(Operation.multiply.apply(pow10(-60), pow10(-30)), pow10(-90))
        XCTAssertEqual(Operation.add.apply(pow10(-100), pow10(-100)), pow10(-100) * 2, "sums of tiny numbers are not residue")
    }

    func testRepeatedSquaringEndsInErrorWithoutHanging() {
        var c = Calculator()
        let ok = finishes { c = tap("99999 × = × = × = × = × =") }
        XCTAssertTrue(ok, "squaring 99999 five times hung")
        XCTAssertTrue(c.isError)
        XCTAssertEqual(c.displayText, "Error")
    }

    func testRepeatedSquaringOfATinyNumberEndsAtZeroNotAHugeNumber() {
        XCTAssertEqual(tap("0.000000000000001 × = × = × =").displayText, "0")
    }

    func testSavedOutOfRangeNumbersLoadWithoutHanging() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("seed-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("state.json")
        let huge = "1" + String(repeating: "0", count: 150)
        let tiny = "0." + String(repeating: "0", count: 150) + "1"
        for json in [#"{"entry":"\#(huge)","accumulator":"\#(huge)","pending":"add","replacesOnType":true}"#,
                     #"{"entry":"1e300","lastOperand":"\#(huge)","lastOperation":"add","replacesOnType":true}"#,
                     #"{"entry":"\#(tiny)","replacesOnType":true}"#] {
            try json.write(to: url, atomically: true, encoding: .utf8)
            var text = ""
            let ok = finishes {
                let c = StateStore(url: url).load()
                text = c.displayText + c.pendingText + tap("=", from: c).displayText
            }
            XCTAssertTrue(ok, "loading hung: \(json.prefix(40))")
            XCTAssertFalse(text.contains("e1"), text)
        }
    }
}

final class CalculatorUnknownFieldsKeptTests: XCTestCase {
    private func loaded() -> Calculator {
        let json = #"{"entry":"5","memory":"42","tape":[{"expression":"1 + 1","result":"2"}]}"#
        return try! JSONDecoder().decode(Calculator.self, from: Data(json.utf8))
    }
    private func memory(_ c: Calculator) -> JSONValue? { c.unknown["memory"] }

    func testAllClearKeepsUnknownFields() { XCTAssertEqual(memory(tap("AC", from: loaded())), .string("42")) }
    func testErrorKeepsUnknownFields() { XCTAssertEqual(memory(tap("5 ÷ 0 =", from: loaded())), .string("42")) }
    func testTypingAfterErrorKeepsUnknownFields() {
        XCTAssertEqual(memory(tap("5 ÷ 0 = 7", from: loaded())), .string("42"))
        XCTAssertEqual(memory(tap("5 ÷ 0 = .", from: loaded())), .string("42"))
    }
}

final class CalculatorNegligibleDifferenceTests: XCTestCase {
    func testRoundingResidueIsNotShownAsADifference() {
        let c = tap("100 ÷ 3 × 3 − 100 =")
        XCTAssertEqual(c.displayText, "0")
        XCTAssertEqual(c.tape.last?.result, "0")
        XCTAssertEqual(tap("1 ÷ 3 × 3 − 1 =").displayText, "0")
        XCTAssertEqual(tap("100 − 100 ÷ 3 × 3 =").displayText, "0")
    }

    func testGenuineSmallDifferencesSurvive() {
        let c = tap("1.00000000000001 − 1 =")
        XCTAssertEqual(c.displayText, "1e-14")
        XCTAssertEqual(c.tape.last?.result, "1e-14")
        XCTAssertEqual(tap("0.000001 + 1000000 =").tape.last?.result, "1000000.000001")
    }
}

// SPDX-License-Identifier: Apache-2.0
import XCTest
@testable import CalculatorSeed

final class CalculatorEngineTests: XCTestCase {
    /// Presses keys by label through the public key list, so tests read like a person tapping.
    private func run(_ labels: String..., from start: Calculator = Calculator()) -> Calculator {
        labels.reduce(start) { calc, label in
            guard let key = Keypad.all.first(where: { $0.label == label }) else {
                XCTFail("no key labelled \(label)"); return calc
            }
            return key.action(calc)
        }
    }
    private func digits(_ s: String) -> [String] { s.map(String.init) }
    private func tap(_ s: String, from start: Calculator = Calculator()) -> Calculator {
        // Space-separated tokens; digits and "." are single keys.
        s.split(separator: " ").flatMap { tok -> [String] in
            tok.allSatisfy { $0.isNumber || $0 == "." } ? digits(String(tok)) : [String(tok)]
        }.reduce(start) { calc, label in
            guard let key = Keypad.all.first(where: { $0.label == label }) else {
                XCTFail("no key labelled \(label)"); return calc
            }
            return key.action(calc)
        }
    }

    func testFourOperations() {
        XCTAssertEqual(tap("7 + 5 =").entry, "12")
        XCTAssertEqual(tap("7 − 5 =").entry, "2")
        XCTAssertEqual(tap("7 × 5 =").entry, "35")
        XCTAssertEqual(tap("9 ÷ 4 =").entry, "2.25")
    }

    func testDecimalArithmeticIsExact() {
        XCTAssertEqual(tap("0.1 + 0.2 =").entry, "0.3")
    }

    func testChainedOperationsEvaluateLeftToRight() {
        XCTAssertEqual(tap("2 + 3 × 4 =").entry, "20")
    }

    func testPercentOfPendingOperandForAdditionAndPlainDivisionOtherwise() {
        XCTAssertEqual(tap("200 + 10 % =").entry, "220")
        XCTAssertEqual(tap("200 × 10 % =").entry, "20")
        XCTAssertEqual(tap("50 %").entry, "0.5")
    }

    func testSignTogglesEntry() {
        XCTAssertEqual(tap("5 ±").entry, "-5")
        XCTAssertEqual(tap("5 ± ±").entry, "5")
        XCTAssertEqual(tap("±").entry, "-0")
        XCTAssertEqual(tap("5 ± + 2 =").entry, "-3")
    }

    func testClearResetsEntryAndPendingButKeepsTape() {
        let done = tap("2 + 3 =")
        let cleared = tap("9 + 4 AC", from: done)
        XCTAssertEqual(cleared.entry, "0")
        XCTAssertNil(cleared.pending)
        XCTAssertEqual(cleared.tape.count, 1)
    }

    func testRepeatedEqualsRepeatsLastOperation() {
        let c = tap("2 + 3 = = =")
        XCTAssertEqual(c.entry, "11")
        XCTAssertEqual(c.tape.map(\.result), ["5", "8", "11"])
    }

    func testDivideByZeroShowsErrorAndRecoversOnNextDigit() {
        let c = tap("5 ÷ 0 =")
        XCTAssertTrue(c.isError)
        XCTAssertEqual(c.tape.count, 0)
        XCTAssertEqual(tap("+ × % ± =", from: c), c, "operators do nothing in error")
        XCTAssertEqual(tap("7", from: c).entry, "7")
        XCTAssertFalse(tap("7", from: c).isError)
    }

    func testEntryEdgeCases() {
        XCTAssertEqual(tap("0 0 7").entry, "7")
        XCTAssertEqual(tap("1 . . 5").entry, "1.5")
        XCTAssertEqual(tap(".").entry, "0.")
        XCTAssertEqual(tap(String(repeating: "9 ", count: 20)).entry.count, Calculator.maxDigits)
    }

    func testTapeIsCapped() {
        var c = Calculator()
        for _ in 0..<(Calculator.maxTape + 5) { c = tap("1 + 1 =", from: c) }
        XCTAssertEqual(c.tape.count, Calculator.maxTape)
    }
}

final class KeypadLayoutTests: XCTestCase {
    private func added(_ count: Int) -> [Key] { (0..<count).map { Key("k\($0)", look: .added) { $0 } } }
    private func labels(_ count: Int) -> [[String]] { Keypad.grownRows(added(count)).map { $0.map(\.label) } }

    func testNewKeyTakesTheBlankKeysPlaceAndTheBlankMovesOn() {
        XCTAssertEqual(labels(0), [[""]])
        XCTAssertEqual(labels(1), [["k0", ""]])
        XCTAssertEqual(labels(3), [["k0", "k1", "k2", ""]])
    }

    func testAFullRowStartsANewOneAboveSoOlderKeysStayPut() {
        XCTAssertEqual(labels(4), [[""], ["k0", "k1", "k2", "k3"]])
        XCTAssertEqual(labels(5), [["k4", ""], ["k0", "k1", "k2", "k3"]])
    }

    func testBlankKeyFillsWhatIsLeftOfItsRow() {
        for count in 0...12 {
            for row in Keypad.grownRows(added(count)) {
                XCTAssertEqual(row.map(\.columns).reduce(0, +), Keypad.columns, "\(count) added")
            }
        }
    }

    func testAWideKeyThatDoesNotFitStartsItsOwnRow() {
        let wide = Key("wide", look: .added, columns: 2) { $0 }
        XCTAssertEqual(Keypad.grownRows(added(3) + [wide]).map { $0.map(\.label) }, [["wide", ""], ["k0", "k1", "k2"]])
    }

    func testMainPadRowsAreFull() {
        for row in Keypad.rows { XCTAssertEqual(row.map(\.columns).reduce(0, +), Keypad.columns) }
    }
}

final class CalculatorStoreTests: XCTestCase {
    private var dir: URL!
    private var url: URL { dir.appendingPathComponent("state.json") }

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("seed-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    private func key(_ label: String) -> Key { Keypad.all.first { $0.label == label }! }

    func testEveryPressSurvivesReload() {
        let model = CalculatorModel(store: StateStore(url: url))
        for label in ["1", "2", "+", "3", "="] + ["4", "×", "5"] {
            model.press(key(label))
            let reloaded = StateStore(url: url).load()
            XCTAssertEqual(reloaded, model.calculator, "after \(label)")
        }
        let reloaded = StateStore(url: url).load()
        XCTAssertEqual(reloaded.tape.map(\.result), ["15"])
        XCTAssertEqual(reloaded.entry, "5")
        XCTAssertEqual(reloaded.pending, .multiply)
    }

    func testUnknownFieldsAreIgnored() throws {
        let json = #"{"entry":"42","futureField":{"a":[1,2]},"tape":[{"expression":"1 + 1","result":"2","extra":true}]}"#
        try json.write(to: url, atomically: true, encoding: .utf8)
        let c = StateStore(url: url).load()
        XCTAssertEqual(c.entry, "42")
        XCTAssertEqual(c.tape.map(\.expression), ["1 + 1"])
        XCTAssertEqual(c.tape.map(\.result), ["2"])
    }

    func testMissingFieldsGetDefaults() throws {
        try #"{"entry":"8"}"#.write(to: url, atomically: true, encoding: .utf8)
        let c = StateStore(url: url).load()
        XCTAssertEqual(c.entry, "8")
        XCTAssertEqual(c.tape, [])
        XCTAssertNil(c.pending)
        XCTAssertFalse(c.isError)
    }

    func testCorruptFileStartsCleanWithoutCrashing() throws {
        try Data([0xFF, 0x00, 0x7B]).write(to: url)
        XCTAssertEqual(StateStore(url: url).load(), Calculator())
        try #"{"entry":"not a number","accumulator":"x","pending":"bogus"}"#.write(to: url, atomically: true, encoding: .utf8)
        XCTAssertEqual(StateStore(url: url).load(), Calculator())
    }

    func testMissingFileStartsClean() {
        XCTAssertEqual(StateStore(url: url).load(), Calculator())
    }
}

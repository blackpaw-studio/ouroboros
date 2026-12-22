// SPDX-License-Identifier: Apache-2.0
import XCTest
@testable import CalculatorSeed

/// Press keys by label, space separated; digits and "." are single keys.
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

final class CalculatorPrecisionTests: XCTestCase {
    func testRoundingForDisplayNeverFeedsBackIntoTheMaths() {
        XCTAssertEqual(tap("2 ÷ 3 × 3 =").displayText, "2")
        XCTAssertEqual(tap("1 ÷ 3 × 3 =").displayText, "1")
        XCTAssertEqual(tap("0.1 + 0.2 =").displayText, "0.3")
        XCTAssertEqual(tap("1 ÷ 3 =").displayText, "0.333333333333333")
        XCTAssertEqual(tap("2 ÷ 3 × 3 =").tape.last?.result, "2")
    }

    func testTinyProductIsNotShownAsZero() {
        let c = tap("0.000001 × 0.0000001 =")
        XCTAssertEqual(c.displayText, "1e-13")
        XCTAssertEqual(c.tape.last?.result, "1e-13")
    }

    func testHugeResultUsesExponentFormAndStaysUsableAsAnOperand() {
        let c = tap("999999999999999 × 999999999999999 =")
        XCTAssertEqual(c.displayText, "9.99999999999998e29")
        XCTAssertEqual(tap("+ 1 =", from: c).displayText, "9.99999999999998e29")
        XCTAssertEqual(tap("÷ 3 × 3 =", from: c).displayText, "9.99999999999998e29")
    }

    func testTinyResultStaysUsableAsAnOperand() {
        let c = tap("0.000001 × 0.0000001 =")
        XCTAssertEqual(tap("× 10000000 =", from: c).displayText, "0.000001")
        XCTAssertEqual(tap("× 10000000000000 =", from: c).displayText, "1")
    }

    func testOverflowIsAnError() {
        // 1e30, then squared repeatedly: 1e60, 1e120, 1e240 is out of range.
        let c = tap("999999999999999 × 999999999999999 = × = × = ×  =")
        XCTAssertTrue(c.isError)
    }
}

final class CalculatorEntryTests: XCTestCase {
    func testSignBeforeTypingAnOperand() {
        XCTAssertEqual(tap("5 × ± 3 =").entry, "-15")
        XCTAssertEqual(tap("5 + ± 3 =").entry, "2")
        XCTAssertEqual(tap("± 5").entry, "-5")
    }

    func testPendingMinusIsVisible() {
        XCTAssertEqual(tap("5 × ±").displayText, "-0")
        XCTAssertEqual(tap("± ±").displayText, "0")
        XCTAssertEqual(tap("5 × ± .").displayText, "-0.")
    }

    func testChangingTheOperatorDoesNotEvaluateEarly() {
        XCTAssertEqual(tap("2 + × 3 =").entry, "6")
        XCTAssertEqual(tap("2 + × ").pending, .multiply)
        XCTAssertTrue(tap("2 + ×").tape.isEmpty)
    }

    func testPercentWithPendingMinus() {
        XCTAssertEqual(tap("200 − 10 % =").entry, "180")
    }

    func testTypingAfterEqualsStartsFresh() {
        let c = tap("2 + 3 = 7")
        XCTAssertEqual(c.entry, "7")
        XCTAssertNil(c.pending)
        XCTAssertEqual(c.tape.count, 1)
    }
}

final class CalculatorPersistenceTests: XCTestCase {
    private var dir: URL!
    private var url: URL { dir.appendingPathComponent("state.json") }
    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("seed-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    private func reload() -> Calculator { StateStore(url: url).load() }
    private func write(_ json: String) throws { try json.write(to: url, atomically: true, encoding: .utf8) }
    private func saved() throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }

    func testPendingMinusSurvivesReload() {
        let store = StateStore(url: url)
        store.save(tap("5 × ±"))
        XCTAssertEqual(tap("3 =", from: reload()).entry, "-15")
        XCTAssertEqual(reload().displayText, "-0")
    }

    func testHugeAndTinyResultsSurviveReloadAndStayOperands() {
        let store = StateStore(url: url)
        store.save(tap("999999999999999 × 999999999999999 ="))
        XCTAssertEqual(reload().displayText, "9.99999999999998e29")
        XCTAssertEqual(tap("+ 1 =", from: reload()).displayText, "9.99999999999998e29")
        store.save(tap("0.000001 × 0.0000001 ="))
        XCTAssertEqual(tap("× 10000000000000 =", from: reload()).displayText, "1")
    }

    func testErrorStateSurvivesReload() {
        StateStore(url: url).save(tap("5 ÷ 0 ="))
        XCTAssertTrue(reload().isError)
        XCTAssertEqual(reload().displayText, "Error")
    }

    func testPendingOperationWithNoLeftSideIsDroppedOnLoad() throws {
        try write(#"{"entry":"5","pending":"add"}"#)
        XCTAssertNil(reload().pending)
        XCTAssertEqual(reload().entry, "5")
    }

    func testUnknownFieldsSurviveALoadAndSave() throws {
        try write(#"{"entry":"4","future":{"a":[1,"x",null]},"tape":[{"expression":"1 + 1","result":"2","note":"hi"}]}"#)
        let store = StateStore(url: url)
        store.save(tap("5", from: store.load()))
        let file = try saved()
        XCTAssertEqual(file["entry"] as? String, "45")
        XCTAssertEqual((file["future"] as? [String: Any])?["a"] as? NSArray, [1, "x", NSNull()])
        let tape = try XCTUnwrap(file["tape"] as? [[String: Any]])
        XCTAssertEqual(tape.first?["note"] as? String, "hi")
        XCTAssertEqual(tape.first?["result"] as? String, "2")
    }

    func testOneBadTapeElementDoesNotDropTheRest() throws {
        try write(#"{"tape":[{"expression":"1 + 1","result":"2"},null,5,{"expression":"2 + 2"},{"expression":"3 + 3","result":"6"}]}"#)
        XCTAssertEqual(reload().tape.map(\.result), ["2", "6"])
    }

    func testTapeThatIsNotAnArrayIsEmpty() throws {
        try write(#"{"entry":"9","tape":"oops"}"#)
        XCTAssertEqual(reload().tape, [])
        XCTAssertEqual(reload().entry, "9")
    }
}

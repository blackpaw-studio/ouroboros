// SPDX-License-Identifier: Apache-2.0
import Foundation

// The key list. Most edits to the calculator are an entry in here.
//
// A key is a label, a look, and a pure function from one calculator state to the next. To add one, append a
// `Key` to the end of `Keypad.extras`. It lands where the blank key was and the blank key moves on, so no layout
// work is needed. Use `Calculator.applying(_:)` to transform the number on screen:
//
//     Key("×2", look: .added, accessibilityLabel: "Double") { $0.applying { $0 * 2 } }
//
// Keep labels to about 12 characters. A label with a space may wrap onto two lines.

/// How a key is drawn. The view maps each look to colours, so a new key never needs view changes.
/// `added` is for keys the calculator has grown; the last one in `Keypad.extras` is drawn brightest.
enum KeyLook { case digit, function, operation, equals, added, edit }

struct Key: Identifiable {
    let label: String
    let look: KeyLook
    let accessibilityLabel: String
    /// How many of the pad's columns the key spans.
    var columns: Int
    let action: (Calculator) -> Calculator
    var id: String { label.isEmpty ? "edit" : label }

    init(_ label: String, look: KeyLook = .digit, accessibilityLabel: String? = nil, columns: Int = 1,
         action: @escaping (Calculator) -> Calculator) {
        self.label = label
        self.look = look
        self.accessibilityLabel = accessibilityLabel ?? label
        self.columns = min(max(columns, 1), Keypad.columns)
        self.action = action
    }

    /// The blank, dashed key. The view opens the edit prompt for it; pressing it changes no state.
    static let edit = Key("", look: .edit, accessibilityLabel: "Change this calculator") { $0 }

    static func digit(_ d: Int, columns: Int = 1) -> Key {
        Key(String(d), columns: columns) { $0.entering(digit: d) }
    }
    static func operation(_ op: Operation) -> Key {
        Key(op.symbol, look: .operation, accessibilityLabel: op.spokenName) { $0.choosing(op) }
    }
}

enum Keypad {
    static let columns = 4

    /// The main pad, row by row. It never moves, however many keys are added above it.
    static let rows: [[Key]] = [
        [Key("AC", look: .function, accessibilityLabel: "All clear") { $0.cleared() },
         Key("±", look: .function, accessibilityLabel: "Plus minus") { $0.negated() },
         Key("%", look: .function, accessibilityLabel: "Percent") { $0.percented() },
         .operation(.divide)],
        [.digit(7), .digit(8), .digit(9), .operation(.multiply)],
        [.digit(4), .digit(5), .digit(6), .operation(.subtract)],
        [.digit(1), .digit(2), .digit(3), .operation(.add)],
        [.digit(0, columns: 2),
         Key(".", accessibilityLabel: "Decimal point") { $0.enteringDot() },
         Key("=", look: .equals, accessibilityLabel: "Equals") { $0.evaluated() }],
    ]

    /// Added keys, oldest first. Append new ones at the end so the others keep their places.
    static let extras: [Key] = []

    static var all: [Key] { extras + rows.flatMap { $0 } }

    /// The added keys and the blank key, top row first. Rows fill left to right, starting with the one that touches
    /// the main pad and growing upward. The blank key takes whatever is left of the top row.
    static func grownRows(_ extras: [Key]) -> [[Key]] {
        func free(_ row: [Key]) -> Int { columns - row.reduce(0) { $0 + $1.columns } }
        let filled = extras.reduce([[]] as [[Key]]) { rows, key in
            let row = rows[rows.count - 1]
            return key.columns <= free(row) ? rows.dropLast() + [row + [key]] : rows + [[key]]
        }
        let top = filled[filled.count - 1]
        var blank = Key.edit
        blank.columns = free(top) == 0 ? columns : free(top)
        let rows = free(top) == 0 ? filled + [[blank]] : filled.dropLast() + [top + [blank]]
        return rows.reversed()
    }
}

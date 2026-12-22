// SPDX-License-Identifier: Apache-2.0
import Testing
@testable import EditRunKit

/// The iPhone's sheet and the editor above it: which size the sheet takes, and what it covers.
@Suite struct PreviewSheetLayoutTests {
    typealias L = PreviewSheetLayout

    /// An iPhone's screen: the code starts under the file tabs and the keyboard takes the bottom.
    private let editorTop = 162.0, keyboardTop = 538.0, screenBottom = 874.0

    @Test func typingShrinksTheMediumSheetAndTheKeyboardsEndBringsItBack() {
        let typing = L().typing(true)
        #expect(typing.size == .typing)
        #expect(typing.typing(false).size == .medium)
    }

    @Test func aSheetMadeLargeStaysLarge() {
        let large = L().chose(.large)
        #expect(large.typing(true).size == .large)
        #expect(large.typing(true).typing(false).size == .large)
    }

    @Test func draggingItLargeWhileTypingEndsTheTyping() {
        #expect(!L().shown().typing(true).endsTyping)
        #expect(L().shown().typing(true).chose(.large).endsTyping)
    }

    /// The keyboard is for the agent's chat, over a large preview that made way for it.
    @Test func typingInAnotherSheetIsNotEnded() {
        let large = L().shown().chose(.large)
        #expect(!large.hidden().typing(true).endsTyping)
        #expect(large.hidden().shown().size == .large, "it still comes back as it was")
    }

    /// Flicked away, or turned into a column: nothing covers the code any more.
    @Test func typingWithTheSheetGoneIsNotEnded() {
        #expect(!L().shown().chose(.large).closed().typing(true).endsTyping)
    }

    @Test func aSheetOpenedAgainDoesNotCoverTheCodeBeingTyped() {
        let reopened = L().shown().chose(.large).closed().typing(true).shown()
        #expect(reopened.size == .typing)
        #expect(!reopened.endsTyping)
    }

    /// SwiftUI reports the size it was given as a choice too.
    @Test func theTypingSizeIsNeverTheUsersChoice() {
        #expect(L().typing(true).chose(.typing).typing(false).size == .medium)
        #expect(L().chose(.large).chose(.typing).size == .large)
    }

    @Test func showingALineUncoversTheEditor() {
        #expect(L().chose(.large).revealingEditor().size == .medium)
        #expect(L().revealingEditor().size == .medium)
    }

    @Test func typingSharesTheRoomAboveTheKeyboard() throws {
        let height = try #require(L.typingHeight(editorTop: editorTop, keyboardTop: keyboardTop, screenBottom: screenBottom))
        let sheetTop = screenBottom - height
        let code = sheetTop - editorTop, preview = keyboardTop - sheetTop
        #expect(code > 0 && preview > 0)
        #expect(preview >= code, "the preview's header needs room too")
        #expect(code >= L.minimumCode)
    }

    @Test func withNoRoomForBothTheCodeComesFirst() {
        #expect(L.typingHeight(editorTop: 100, keyboardTop: 180, screenBottom: 400) == nil)
    }

    @Test("the editor's last line clears the sheet with a gap", arguments: [(538.0, 313.0), (874.0, 437.0)])
    func editorInset(editorBottom: Double, sheetTop: Double) {
        #expect(L.editorInset(editorBottom: editorBottom, sheetTop: sheetTop) > editorBottom - sheetTop)
    }

    @Test("a sheet below the editor doesn't inset it")
    func noInset() {
        #expect(L.editorInset(editorBottom: 400, sheetTop: 437) == 0)
    }
}

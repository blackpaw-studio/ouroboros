// SPDX-License-Identifier: Apache-2.0
import Testing
@testable import EditRunKit

/// When the pane is presented: wanted by its toggle, and on an iPhone never at the same time as another sheet.
@Suite struct PreviewPanePresentationTests {
    typealias P = PreviewPanePresentation

    private func pane(isSheet: Bool = true, isWanted: Bool = true, isOther: Bool = false) -> P {
        P().wanting(isWanted).hosted(inSheet: isSheet).besideOther(isOther)
    }

    @Test func theToggleShowsAndHidesIt() {
        #expect(!P().isPresented)
        #expect(pane().isPresented)
        #expect(!pane().wanting(false).isPresented)
    }

    @Test func anotherSheetHidesItOnlyWhereItIsASheetItself() {
        #expect(!pane(isSheet: true, isOther: true).isPresented)
        #expect(pane(isSheet: false, isOther: true).isPresented)
    }

    @Test func itComesBackOnceTheOtherSheetHasGone() {
        let hidden = pane().besideOther(true)
        #expect(hidden.isHidden)
        let returned = hidden.besideOther(false)
        #expect(returned.isPresented)
        #expect(!returned.isHidden)
    }

    /// SwiftUI reports the sheet it took down through the same binding as a swipe.
    @Test func theSystemTakingItDownForAnotherSheetIsNotTheUserClosingIt() {
        let hidden = pane(isOther: true).dismissed()
        #expect(hidden.isWanted)
        #expect(hidden.besideOther(false).isPresented)
    }

    @Test func aSwipeClosesItForGood() {
        let closed = pane().dismissed()
        #expect(!closed.isWanted)
        #expect(!closed.besideOther(true).besideOther(false).isPresented)
    }

    @Test func askedForBehindAnotherSheetItComesAfterwards() {
        let asked = pane(isWanted: false, isOther: true).wanting(true)
        #expect(!asked.isPresented)
        #expect(asked.besideOther(false).isPresented)
    }

    @Test func closedByItsToggleWhileHiddenItStaysClosed() {
        #expect(!pane(isOther: true).wanting(false).besideOther(false).isPresented)
    }

    @Test func theToggleTakesAwayAPaneThatIsOnScreen() {
        #expect(!pane().toggled().isWanted)
        #expect(!pane(isSheet: false, isOther: true).toggled().isWanted)
    }

    /// Under the agent's sheet the toolbar can still be tapped: the tap has to do something to see.
    @Test("behind another sheet the toggle brings the pane up in its place", arguments: [true, false])
    func toggledBehindAnotherSheet(isWanted: Bool) {
        let toggled = pane(isWanted: isWanted, isOther: true).toggled()
        #expect(toggled.isPresented)
    }

    @Test func wideningWithAnotherSheetUpShowsItAsAColumn() {
        #expect(pane(isOther: true).hosted(inSheet: false).isPresented)
    }
}

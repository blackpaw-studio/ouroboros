// SPDX-License-Identifier: Apache-2.0
import Testing
@testable import EditRunKit

@Suite struct AnswerPresentationTests {
    @Test func askedForWithNothingElseUpItOpensAtOnce() {
        var answer = AnswerPresentation()
        #expect(answer.show(isPromptUp: false) == false)
        #expect(answer.isPresented && answer.isHolding)
    }

    @Test func askedForOverThePromptItWaitsUntilThePromptIsGone() {
        var answer = AnswerPresentation()
        #expect(answer.show(isPromptUp: true) == true)   // the prompt must close
        #expect(!answer.isPresented, "it can't be presented over a sheet that is still there")
        #expect(answer.isHolding, "a swap must not start in the gap")
        answer.promptGone()
        #expect(answer.isPresented)
    }

    @Test func clearingAtAnyPointLeavesNothingHoldingTheScreen() {
        for ask in [false, true] {
            var answer = AnswerPresentation()
            _ = answer.show(isPromptUp: ask)
            answer.clear()
            #expect(!answer.isHolding && !answer.isPresented)
            answer.promptGone()   // a late callback from before changes nothing
            #expect(!answer.isHolding && !answer.isPresented)
        }
    }

    @Test func aSheetThatNeverAppearsStopsHoldingTheScreen() {
        var answer = AnswerPresentation()
        _ = answer.show(isPromptUp: false)
        answer.presentationTimedOut()
        #expect(!answer.isHolding && !answer.isPresented)
    }

    @Test func aSheetThatAppearedIsNotTimedOut() {
        var answer = AnswerPresentation()
        _ = answer.show(isPromptUp: false)
        answer.appeared()
        answer.presentationTimedOut()
        #expect(answer.isPresented)
    }

    @Test func askingTwiceDoesNotRestartIt() {
        var answer = AnswerPresentation()
        _ = answer.show(isPromptUp: false)
        answer.appeared()
        #expect(answer.show(isPromptUp: false) == false)
        #expect(answer.isPresented)
    }

    @Test func aTimeoutWhileStillWaitingForThePromptAlsoLetsGo() {
        var answer = AnswerPresentation()
        _ = answer.show(isPromptUp: true)
        answer.presentationTimedOut()   // the waiting step was cancelled by a second ask, so nothing else will move it on
        #expect(!answer.isHolding)
    }

    // MARK: Stray taps

    /// On screen at `start`.
    private func shown(byItself: Bool, overThePrompt: Bool = false, isVoiceOverOn: Bool = false, at start: ContinuousClock.Instant) -> AnswerPresentation {
        var answer = AnswerPresentation()
        if answer.show(isPromptUp: overThePrompt, byItself: byItself) { answer.promptGone() }
        answer.appeared(at: start, isVoiceOverOn: isVoiceOverOn)
        return answer
    }

    /// It comes up over the keypad, where the next tap was meant for a key.
    @Test(arguments: [false, true]) func openedByItselfItTakesNoAnswerAtFirst(overThePrompt: Bool) {
        let start = ContinuousClock.now, answer = shown(byItself: true, overThePrompt: overThePrompt, at: start)
        #expect(!answer.takesAnswers(at: start) && !answer.takesAnswers(at: start + .seconds(1)))
        #expect(answer.takesAnswers(at: start + .seconds(2)))
    }

    @Test func openedByHandOrWithVoiceOverItAnswersAtOnce() {
        let start = ContinuousClock.now
        #expect(shown(byItself: false, at: start).takesAnswers(at: start))
        #expect(shown(byItself: true, isVoiceOverOn: true, at: start).takesAnswers(at: start))
    }

    @Test func openedAgainByHandItAnswersAtOnce() {
        let start = ContinuousClock.now
        var answer = shown(byItself: true, at: start)
        answer.clear()
        _ = answer.show(isPromptUp: false)
        answer.appeared(at: start, isVoiceOverOn: false)
        #expect(answer.takesAnswers(at: start))
    }

    /// Until it is on screen nobody can have meant it.
    @Test func openingByItselfItTakesNoAnswerYet() {
        var answer = AnswerPresentation()
        _ = answer.show(isPromptUp: false, byItself: true)
        #expect(!answer.takesAnswers(at: .now + .seconds(9)))
    }
}

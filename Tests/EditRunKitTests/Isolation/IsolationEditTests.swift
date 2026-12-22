// SPDX-License-Identifier: Apache-2.0
import Foundation
import Testing
@testable import EditRunKit

/// An edit whose new version wasn't opened because the calculator could read the app's private storage. The way out is to
/// install the app again, which ends this process, so the request has to be on disk.
@MainActor
@Suite struct IsolationEditTests {
    private static let exposed = "isolation: exposed"

    /// Both the new version and the one before it are refused before their code is loaded.
    private func refusedSwap() async throws -> SwapTestHost {
        let host = try SwapTestHost()
        let edit = try await host.readyToSwap()
        host.guests = Dictionary(uniqueKeysWithValues: (0..<12).map { ($0, .failsToStart) })
        _ = await host.swap(to: "new", edit: edit)
        await host.settle()
        return host
    }

    @Test func theOldSourceIsBackAndNothingCountsAsACrash() async throws {
        let host = try await refusedSwap()
        try host.expectAgreement()
        #expect(host.session.phase == .failed(.couldNotSwap("couldn't be signed")))
        #expect(!host.session.neededRepair, "its code isn't to blame")
        #expect(host.driver.leftVersion == nil, "the old version isn't to blame either")
        #expect(host.driver.state.screen == .host(.didNotStart))
        #expect(host.log.filter { $0.hasPrefix("launch") }.count == 2, "the new version and the old one, once each")
    }

    private func phases(_ failure: EditSession.Failure) -> (restoring: EditSession, failed: EditSession, retried: EditSession) {
        var session = EditSession().applying(.submit("add a tip key")).session
        let id = session.editID
        for event in [EditSession.Event.agentEnded(id, .succeeded(launched: false), sourceChanged: true), .swapBegan(id),
                      .swapLost(id, reason: Self.exposed)] { session = session.applying(event).session }
        let failed = session.applying(.restored(id)).session
        return (session, failed, failed.applying(.retry).session)
    }

    @Test func theRequestStaysOnDiskWhileTheCalculatorIsExposed() {
        let edit = phases(.couldNotSwap(Self.exposed))
        #expect(EditLifecycle.keptPromptChange(from: edit.restoring, to: edit.failed, isExposed: true) == .save("add a tip key"))
    }

    @Test func anyOtherFailureToSwapDropsItAsBefore() {
        let edit = phases(.couldNotSwap(Self.exposed))
        #expect(EditLifecycle.keptPromptChange(from: edit.restoring, to: edit.failed, isExposed: false) == .clear)
    }

    @Test func tryingItAgainLaterDropsWhatWasKept() {
        let edit = phases(.couldNotSwap(Self.exposed))
        #expect(EditLifecycle.keptPromptChange(from: edit.failed, to: edit.retried, isExposed: false) == .clear)
    }

    /// The ring opens an empty prompt over the exposed screen. Closing it isn't deleting the request.
    @Test func closingAnEmptyPromptKeepsTheRequestWhileTheCalculatorIsExposed() {
        let failed = phases(.couldNotSwap(Self.exposed)).failed
        #expect(!EditLifecycle.forgetsKeptPrompt(whenPromptClosesWith: "", session: failed, isExposed: true))
        #expect(EditLifecycle.forgetsKeptPrompt(whenPromptClosesWith: "", session: failed, isExposed: false), "any other failure, as before")
        #expect(EditLifecycle.forgetsKeptPrompt(whenPromptClosesWith: "", session: EditSession(), isExposed: true), "it was in the prompt, and was deleted")
        #expect(!EditLifecycle.forgetsKeptPrompt(whenPromptClosesWith: "", session: EditSession(), isOffered: true, isExposed: true))
    }

    /// A reset has no request of its own, and the one it found goes back into the session when it is over.
    @Test func aResetNeverClearsTheKeptRequest() {
        let failed = phases(.couldNotSwap(Self.exposed)).failed
        let resetting = failed.applying(.reset).session
        #expect(resetting.isReset)
        let id = resetting.editID
        let restoring = resetting.applying(.agentEnded(id, .failedBuilds([]), sourceChanged: true)).session
        for isExposed in [true, false] {
            #expect(EditLifecycle.keptPromptChange(from: failed, to: resetting, isExposed: isExposed) == nil, "as it starts")
            #expect(EditLifecycle.keptPromptChange(from: resetting, to: restoring, isExposed: isExposed) == nil, "while it runs")
        }
        let finished = [EditSession.Event.agentEnded(id, .succeeded(launched: false), sourceChanged: true), .swapBegan(id), .swapDrawn(id),
                        .swapProved(id), .journalCleared(id)].reduce(resetting) { $0.applying($1).session }
        #expect(!finished.isReset && finished.phase == failed.phase && finished.prompt == "add a tip key")
        #expect(EditLifecycle.keptPromptChange(from: resetting, to: finished, isExposed: false) == nil, "as it ends")
        #expect(!EditLifecycle.forgetsKeptPrompt(whenPromptClosesWith: "", session: resetting, isExposed: false), "nothing is decided while it runs")
    }

    @Test func otherChangesAreAsTheyWere() {
        let session = EditSession().applying(.submit("add a tip key")).session
        #expect(EditLifecycle.keptPromptChange(from: EditSession(), to: session, isExposed: true) == nil)
    }
}

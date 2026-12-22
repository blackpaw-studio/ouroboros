// SPDX-License-Identifier: Apache-2.0
@testable import AgentKit
import Testing
import Foundation
@testable import EditRunKit

/// The question before outside code runs, as a phase of the session.
@Suite struct AskingTests {
    private typealias ID = EditSession.EditID
    private let one = ID(rawValue: 1)
    static let package = OutsideContent(packages: [.init(name: "a/b", version: "1.0.0", host: "github.com", isDependency: false)])
    static let network = OutsideContent(startsUsingWeb: true)
    static let apple = OutsideContent(startsUsingAppleServices: true)
    static let onlyRead = OutsideContent(pages: [.init(url: "https://a.example/x", host: "a.example")], downloads: [.init(name: "a.png", host: "b.example")])

    private func drive(_ events: [EditSession.Event], from start: EditSession = EditSession()) -> (session: EditSession, effects: [EditSession.Effect]) {
        events.reduce((start, [])) { let step = $0.0.applying($1); return (step.session, $0.1 + step.effects) }
    }
    private func built(_ outside: OutsideContent?, _ id: ID? = nil) -> EditSession.Event {
        .agentEnded(id ?? one, .succeeded(launched: false), sourceChanged: true, outside: outside)
    }
    private func asking(_ outside: OutsideContent = package) -> EditSession { drive([.submit("p"), built(outside)]).session }
    /// The version was opened, crashed, and the last good one is back for the repair.
    private func repairing(after outside: OutsideContent?) -> EditSession {
        drive([.submit("p"), built(outside), .open(one), .swapBegan(one), .swapDrawn(one), .swapFailed(one), .broughtBack(one)]).session
    }

    // MARK: When it asks

    @Test(arguments: [package, network, apple]) func aVersionWithOutsideCodeWaitsBeforeAnySwap(outside: OutsideContent) {
        let (session, effects) = drive([.submit("p"), built(outside)])
        #expect(session.phase == .asking(outside) && effects == [.begin(one, prompt: "p")])
        #expect(session.applying(.swapBegan(one)).session == session, "no swap can begin")
    }

    @Test(arguments: [nil, onlyRead, OutsideContent()]) func nothingElseAsks(outside: OutsideContent?) {
        #expect(drive([.submit("p"), built(outside)]).session.phase == .readyToSwap)
    }

    @Test func aResetNeverAsksAndACancelledOrFailedBuildHasNothingToOpen() {
        #expect(drive([.reset, built(Self.package)]).session.phase == .readyToSwap)
        #expect(drive([.submit("p"), .cancel, built(Self.package)]).session.phase == .restoring(after: .idle, error: nil))
        #expect(drive([.submit("p"), .agentEnded(one, .failedBuilds([]), sourceChanged: true, outside: Self.package)]).session.phase
                == .restoring(after: .failed(.didNotBuild), error: nil))
    }

    // MARK: What each event does

    @Test func openGoesOnAsUsual() {
        let step = asking().applying(.open(one))
        #expect(step.session.phase == .readyToSwap && step.effects.isEmpty)
        #expect(step.session.applying(.open(one)).session == step.session, "a second tap does nothing")
        #expect(step.session.applying(.dontOpen(one)).session == step.session)
    }

    @Test func dontOpenUndoesItAndIsNoFailure() {
        let step = asking().applying(.dontOpen(one))
        #expect(step.session.phase == .restoring(after: .idle, error: nil) && step.effects == [.restoreSource(one)])
        let end = step.session.applying(.restored(one)).session
        #expect(end.phase == .idle && !end.canRetry && end.offeredPrompt == nil && end.canSubmit)
        #expect(EditStatus(phase: end.phase, message: nil) == nil)
    }

    /// A Cancel can arrive just as the question does.
    @Test func cancelUndoesItToo() {
        #expect(asking().canCancel)
        let step = asking().applying(.cancel)
        #expect(step.session.phase == .restoring(after: .idle, error: nil) && step.effects == [.restoreSource(one)])
    }

    @Test func nothingElseStartsOrChangesIt() {
        let session = asking()
        #expect(session.isBusy && !session.canSubmit && !session.canRetry)
        #expect(session.applying(.submit("q")).effects == [.rejectPrompt])
        let others: [EditSession.Event] = [.submit("q"), .reset, .retry, .retryRestore(one), .dismiss, .activity(one, .writing), built(nil), .swapBegan(one), .swapDrawn(one),
                                           .swapProved(one), .swapFailed(one), .swapKilled(one), .swapUndone(one), .restored(one), .journalCleared(one),
                                           .beginFailed(one, reason: "x"), .broughtBack(one), .open(ID(rawValue: 9)), .dontOpen(ID(rawValue: 9))]
        for event in others { #expect(session.applying(event).session == session, "\(event)") }
    }

    @Test func theControlsKnowItIsWaiting() {
        let phase = asking().phase
        #expect(!EditLifecycle.stopsAgentOnBackground(phase), "leaving the app keeps the question")
        #expect(!EditLifecycle.shouldStartSwap(phase: phase, editID: one, runIsThisEdit: true, isSheetUp: false, swapInFlight: nil))
        #expect(!ResetRule.isOffered(phase: phase, activity: nil, isRecoveryPending: false, isExposed: false, current: 1, original: nil))
        #expect(GoBackRule.refusal(phase: phase, activity: nil, isRecoveryPending: false) == GoBackRule.waitingForAnswer)
        let status = EditStatus(phase: phase, message: nil)
        #expect(status?.title == "Ready to open" && status?.actions == [.review] && status?.tone == .notice)
    }

    @Test func theQuestionOpensByItselfOnceAndNotOverAnotherSheet() {
        let phase = asking().phase
        #expect(EditLifecycle.opensQuestion(phase: phase, wasShown: false, isSheetUp: false))
        #expect(!EditLifecycle.opensQuestion(phase: phase, wasShown: true, isSheetUp: false))
        #expect(!EditLifecycle.opensQuestion(phase: phase, wasShown: false, isSheetUp: true))
        #expect(!EditLifecycle.opensQuestion(phase: .readyToSwap, wasShown: false, isSheetUp: false))
    }

    // MARK: A repair

    @Test func aRepairThatAddsNothingNewDoesNotAskAgain() {
        #expect(repairing(after: Self.package).applying(built(Self.package)).session.phase == .readyToSwap)
        #expect(repairing(after: Self.network).applying(built(Self.network)).session.phase == .readyToSwap)
    }

    @Test func aRepairThatStartsUsingTheInternetAsksAboutThat() {
        let both = OutsideContent(packages: Self.package.packages, startsUsingWeb: true)
        let session = repairing(after: Self.package).applying(built(both)).session
        #expect(session.phase == .asking(Self.network) && session.neededRepair)
        #expect(session.applying(.dontOpen(one)).session.phase == .restoring(after: .idle, error: nil))
        #expect(session.applying(.open(one)).session.phase == .readyToSwap)
    }

    @Test func aRepairAsksWhenTheFirstVersionDidNot() {
        let session = drive([.submit("p"), built(nil), .swapBegan(one), .swapDrawn(one), .swapFailed(one), .broughtBack(one), built(Self.network)]).session
        #expect(session.phase == .asking(Self.network))
    }

    /// Saying yes to a map is not saying yes to sending things anywhere, nor the other way round.
    @Test(arguments: [(apple, network), (network, apple)]) func agreeingToOneKindOfInternetUseIsNotAgreeingToTheOther(first: OutsideContent, second: OutsideContent) {
        let both = OutsideContent(startsUsingWeb: true, startsUsingAppleServices: true)
        #expect(repairing(after: first).applying(built(both)).session.phase == .asking(second))
        #expect(repairing(after: first).applying(built(first)).session.phase == .readyToSwap)
        #expect(repairing(after: both).applying(built(both)).session.phase == .readyToSwap)
    }

    @Test func theNextEditAsksAnew() {
        let two = ID(rawValue: 2)
        let done = drive([.open(one), .swapBegan(one), .swapDrawn(one), .swapProved(one), .journalCleared(one)], from: asking()).session
        #expect(drive([.submit("q"), built(Self.package, two)], from: done).session.phase == .asking(Self.package))
    }

    // MARK: The Log

    @Test func theLogSaysYouChoseNotToOpenIt() {
        func ending(_ answer: EditSession.Event) -> AttemptLog.Ending? {
            var log = AttemptLog(), session = asking(), found: AttemptLog.Ending?
            for event in [answer, .restoreFailed(one, reason: "full"), .retry, .restored(one)] {
                let next = session.applying(event).session
                found = log.ending(of: event, from: session.phase, to: next) ?? found
                session = next
            }
            return found
        }
        #expect(ending(.dontOpen(one)) == .ended(.cancelled(reason: "You chose not to open it.")))
        #expect(ending(.cancel) == .ended(.cancelled(reason: AttemptLog.cancelled)))
    }
}

/// On a real disk.
@MainActor @Suite struct AskingDriverTests {
    typealias Host = SwapTestHost

    /// Version 1 is running, and what a new one adds is in the project.
    private func asking() async throws -> (Host, EditSession.EditID, before: Data?) {
        let host = try Host(versions: 2) { files, _ in
            try PackagesResolved(requirements: [.init(url: "https://github.com/a/old", version: "from: 1.0.0")],
                                 pins: [.init(url: "https://github.com/a/old", tag: "1.0.0", commit: nil)]).save(to: files.projects.directory(files.project.id))
        }
        let before = list(host)
        #expect(await host.open())
        _ = host.apply(.submit("add a tip key"))
        try host.disk.journal.begin(prompt: "add a tip key")
        try host.files.setSource("// new\n")
        let folder = host.files.files.projects.directory(host.files.files.project.id)
        try PackagesResolved.load(from: folder).absorbingPins(of: PackageResolution(pins: [])).save(to: folder)
        #expect(list(host) != before)
        let id = host.session.editID
        #expect(host.apply(.agentEnded(id, .succeeded(launched: false), sourceChanged: true, outside: AskingTests.package)).isEmpty)
        host.log = []
        return (host, id, before)
    }

    private func list(_ host: Host) -> Data? {
        try? Data(contentsOf: host.files.files.projects.directory(host.files.files.project.id).appendingPathComponent(PackagesResolved.fileName))
    }

    @Test func dontOpenPutsEverythingBackExactlyAndKeepsNoVersion() async throws {
        let (host, id, before) = try await asking()
        #expect(host.session.phase == .asking(AskingTests.package) && host.log.isEmpty && host.installed == "one")
        #expect(host.apply(.dontOpen(id)) == [.restoreSource(id)])
        await host.driver.restoreSource(id)
        #expect(host.session.phase == .idle && list(host) == before)
        #expect(try host.source() == "source 1" && host.files.store.listed().map(\.number) == [0, 1] && host.current == 1)
        #expect(host.log.isEmpty && host.kept.text == nil, "nothing was covered or launched, and no request waits")
        try host.expectAgreement()
    }

    @Test func aKillWhileItWaitsUndoesItAndOffersTheRequestAgain() async throws {
        let (host, _, before) = try await asking()
        host.restart()
        guard case .ready(let prompt) = await host.driver.recoverAtBoot() else { Issue.record("not recovered"); return }
        #expect(prompt == "add a tip key" && list(host) == before)
        #expect(try host.source() == "source 1" && host.current == 1 && host.installed == "one")
        try host.expectAgreement()
    }

    @Test func onlyOpenLetsItRunAndItsCheckStartsThen() async throws {
        let (host, id, _) = try await asking()
        #expect(host.driver.state.activity == nil)
        #expect(await host.swap(to: "new", edit: id) == .cancelled, "not even when asked to")
        #expect(host.installed == "one" && host.session.phase == .asking(AskingTests.package))
        _ = host.apply(.open(id))
        #expect(await host.swap(to: "new", edit: id) == .swapped)
        #expect(host.installed == "new" && host.session.phase == .idle)
    }
}

@Suite struct OpenQuestionTests {
    private static let all = OutsideContent(
        packages: [.init(name: "acme/charts", version: "2.1.0", host: "github.com", isDependency: false),
                   .init(name: "acme/colors", version: "1.0.3", host: "github.com", isDependency: true, neededBy: ["acme/charts"]),
                   .init(name: "acme/math", version: "3.0.0", host: "github.com", isDependency: false, replaces: "2.9.0")],
        pages: [.init(url: "https://docs.example.org/a", host: "docs.example.org"), .init(url: "https://docs.example.org/b", host: "docs.example.org"),
                .init(url: "https://b.example/c", host: "b.example")],
        downloads: [.init(name: "a.png", host: "cdn.example.org")], startsUsingWeb: true)

    @Test func everyThingHasARowWithWhereItComesFrom() {
        let question = OpenQuestion(Self.all, isRepaired: false)
        #expect(question.rows.map(\.kind) == [.package, .package, .package, .internet, .pages, .downloads])
        #expect(question.rows.map(\.title) == ["charts 2.1.0", "colors 1.0.3", "math 3.0.0", "May use the internet for the first time", "The AI read pages on", "The AI downloaded files from"])
        #expect(question.rows.map(\.details) == [["GitHub: acme/charts"], ["GitHub: acme/colors", "Needed by charts"], ["GitHub: acme/math", "Replaces version 2.9.0"],
                                                 [], ["docs.example.org", "b.example"], ["cdn.example.org"]])
        #expect(question.rows[1].spoken == "Package colors 1.0.3. GitHub: acme/colors. Needed by charts")
        #expect(question.rows[4].spoken == "The AI read pages on docs.example.org, b.example")
    }

    @Test func onlyWhatThereIsIsSaid() {
        #expect(OpenQuestion(AskingTests.network, isRepaired: false).rows.map(\.kind) == [.internet])
        #expect(OpenQuestion(AskingTests.apple, isRepaired: false).rows == [
            .init(kind: .appleServices, title: "May use Apple's online services, such as maps or speech", details: [])])
        let both = OutsideContent(startsUsingWeb: true, startsUsingAppleServices: true)
        #expect(OpenQuestion(both, isRepaired: false).rows.map(\.kind) == [.internet, .appleServices])
    }

    /// The tape needs no permission. What is sent to Apple goes to Apple, and is not the tape.
    @Test func theWarningSaysWhatThisCodeCouldDoAndNoMore() {
        let anywhere = "This code could send your tape, and anything you've allowed, such as contacts or location, somewhere. The app can't see code that hides what it does."
        for outside in [AskingTests.network, AskingTests.package, Self.all, OutsideContent(startsUsingWeb: true, startsUsingAppleServices: true),
                        OutsideContent(packages: AskingTests.package.packages, startsUsingAppleServices: true)] {
            #expect(OpenQuestion(outside, isRepaired: false).warning == anywhere)
        }
        #expect(OpenQuestion(AskingTests.apple, isRepaired: false).warning
                == "This code could send Apple what it looks up, such as a place or what you say. The app can't see code that hides what it does.")
    }

    @Test func afterARepairItSaysSo() {
        #expect(OpenQuestion(Self.all, isRepaired: true).intro != OpenQuestion(Self.all, isRepaired: false).intro)
        #expect(OpenQuestion(Self.all, isRepaired: true).intro.contains("repair"))
    }

    /// Naming the internet isn't using it, so the Log claims no more than the question did.
    @Test func theLogListsItWhetherOrNotItWasKept() {
        let rest = "charts 2.1.0, colors 1.0.3 and math 3.0.0 from GitHub. Its code may use the internet for the first time. The AI read pages on docs.example.org and b.example and downloaded files from cdn.example.org."
        #expect(OpenQuestion.logLine(Self.all, wasKept: true) == "It added \(rest)")
        #expect(OpenQuestion.logLine(Self.all, wasKept: false) == "It would have added \(rest)")
        for wasKept in [true, false] {
            #expect(OpenQuestion.logLine(AskingTests.network, wasKept: wasKept) == "Its code may use the internet for the first time.")
            #expect(OpenQuestion.logLine(AskingTests.apple, wasKept: wasKept) == "Its code may use Apple's online services for the first time.")
            #expect(OpenQuestion.logLine(OutsideContent(startsUsingWeb: true, startsUsingAppleServices: true), wasKept: wasKept)
                    == "Its code may use the internet and Apple's online services for the first time.")
        }
        #expect(OpenQuestion.logLine(AskingTests.onlyRead, wasKept: true) == "The AI read pages on a.example and downloaded files from b.example.")
        #expect(OpenQuestion.logLine(nil, wasKept: true) == nil && OpenQuestion.logLine(OutsideContent(), wasKept: true) == nil)
    }
}

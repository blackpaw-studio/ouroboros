// SPDX-License-Identifier: Apache-2.0
import Testing
@testable import EditRunKit

/// One case per row of the reopening table, as pure values. `RecoveryRunTests` runs the same rows on a disk.
@Suite struct BootPlanTests {
    /// Version 3 is current, installed and whole.
    private let good = BootFacts.Saved(number: 3, app: .init(build: 30, hash: "h30"))
    private var settled: BootFacts {
        BootFacts(current: good, next: 4, installed: .init(build: 30), pristine: .init(build: 30, hash: "h30"))
    }

    private func inFlight(_ phase: EditJournal.Phase, kind: EditJournal.Kind = .edit, target: Int = 4, replacedData: Int? = nil,
                          keptData: Int? = nil, _ change: (inout BootFacts) -> Void = { _ in }) -> BootFacts {
        var facts = settled
        facts.journal = .inFlight(EditJournal(kind: kind, phase: phase, target: target, prompt: kind == .edit ? "add a key" : "",
                                              replacedData: replacedData, keptData: keptData))
        facts.target = .init(place: kind == .edit ? .candidate : .version(target), build: 40)
        change(&facts)
        return facts
    }

    private func stepOne(_ phase: StepOneJournal.Phase, _ change: (inout BootFacts) -> Void = { _ in }) -> BootFacts {
        var facts = BootFacts(journal: .stepOne(StepOneJournal(checkpointID: 7, phase: phase, prompt: "add a key")), next: 0,
                              installed: .init(build: 30, isInStore: false), pristine: .init(build: 30, hash: "h30"))
        facts.stepOnePrevious = .init(build: 20, hash: "h20")
        facts.latestCheckpoint = 7
        facts.hasStepOneFiles = true
        change(&facts)
        return facts
    }

    private let back: [BootStep] = [.restoreSource(.version(3)), .install(.version(3))]
    private let offered: [BootStep] = [.offer("add a key"), .clearJournal]

    // MARK: The table

    @Test func noJournalJustOpensTheCurrentVersion() {
        #expect(BootPlan.make(settled) == [])
    }

    @Test func nothingIsDoneBeforeTheFirstBuild() {
        #expect(BootPlan.make(BootFacts()) == [])
    }

    @Test func editingRestoresTheSourceAndLeavesTheInstalledAppAlone() {
        #expect(BootPlan.make(inFlight(.editing)) == [.restoreSource(.version(3))] + offered)
    }

    @Test func swappingRestoresBothAndOffersThePrompt() {
        #expect(BootPlan.make(inFlight(.swapping)) == back + offered)
    }

    @Test func swappingPutsTheDataFromBeforeBackFirstIfOtherDataWasTried() {
        let other = inFlight(.swapping, kind: .goBack, target: 1, replacedData: 100, keptData: 99)
        #expect(BootPlan.make(other) == [.putBackData(99)] + back + [.clearJournal])
        // Something may have been typed in it, and goes with that data.
        var drawn = other
        drawn.hasDrawn = true
        #expect(BootPlan.make(drawn) == [.putBackData(99), .tell(.entriesSetAside)] + back + [.clearJournal])
    }

    @Test func otherwiseTheDataStaysWithWhatWasTypedSince() {
        let facts = inFlight(.swapping, kind: .goBack, target: 1, keptData: 99) { $0.hasDrawn = true }
        #expect(BootPlan.make(facts) == back + [.clearJournal])
    }

    @Test func provingOpensTheNewVersionAgain() {
        let facts = inFlight(.proving) { $0.installed = .init(build: 40) }
        #expect(BootPlan.make(facts) == [.restoreSource(.candidate), .prove(4)])
    }

    @Test func provingInstallsTheNewVersionWhenItIsNotWhatIsInstalled() {
        #expect(BootPlan.make(inFlight(.proving)) == [.restoreSource(.candidate), .install(.candidate), .prove(4)])
    }

    /// It took the app down twice. Quitting the app in between says nothing about it.
    @Test func provingASecondTimeIsAFailedSwapUnlessTheAppWasLeft() {
        var facts = inFlight(.proving) { $0.installed = .init(build: 40) }
        guard case .inFlight(let change) = facts.journal else { return }
        facts.journal = .inFlight(change.checkedAgain())
        #expect(BootPlan.make(facts) == back + offered)
        facts.endedAway = true
        #expect(BootPlan.make(facts) == [.restoreSource(.candidate), .prove(4)])
    }

    @Test func provingAGoBackKeepsTheDataItRanOn() {
        let facts = inFlight(.proving, kind: .goBack, target: 1, keptData: 99) { $0.installed = .init(build: 40) }
        #expect(BootPlan.make(facts) == [.restoreSource(.version(1)), .prove(1)])
    }

    @Test func provingAVersionThatIsGoneOrDamagedIsAFailedSwap() {
        #expect(BootPlan.make(inFlight(.proving) { $0.target = nil }) == back + offered)
        #expect(BootPlan.make(inFlight(.proving) { $0.target?.isUsable = false }) == back + offered)
    }

    @Test func corruptRestoresBothWithNoCompile() {
        var facts = settled
        facts.journal = .corrupt
        #expect(BootPlan.make(facts) == back + [.tell(.requestLost), .clearJournal])
    }

    @Test(arguments: [EditJournal.Phase.swapping, .proving])
    func aVersionThatIsAlreadyCurrentIsKept(phase: EditJournal.Phase) {
        let edit = inFlight(phase, target: 3) { $0.target = .init(place: .version(3), build: 30) }
        #expect(BootPlan.make(edit) == [.clearJournal])
        let goBack = inFlight(phase, kind: .goBack, target: 3, keptData: 99)
        #expect(BootPlan.make(goBack) == [.clearJournal], "it was kept with the data it ran on")
        let onOther = inFlight(phase, kind: .goBack, target: 3, replacedData: 100, keptData: 99)
        #expect(BootPlan.make(onOther) == [.tell(.usingEarlierData), .clearJournal])
    }

    /// Other data is tried on the current version, so its journal names that one from the start.
    @Test func triedOtherDataIsPutBackOrTriedAgainThoughTheVersionIsCurrent() {
        let current: (inout BootFacts) -> Void = { $0.target = .init(place: .version(3), build: 30) }
        #expect(BootPlan.make(inFlight(.swapping, kind: .retryData, target: 3, replacedData: 100, keptData: 99, current))
                == [.putBackData(99)] + back + [.giveUpOnOtherData, .clearJournal])
        #expect(BootPlan.make(inFlight(.proving, kind: .retryData, target: 3, replacedData: 100, keptData: 99, current)) == [.restoreSource(.version(3)), .prove(3)])
    }

    /// What is installed is only being tried, so it is never taken for a version that works.
    @Test func openingAnywayIsStartedOverFromWhatIsSavedUnlessItHadDrawn() {
        let damaged: (inout BootFacts) -> Void = {
            $0.target = nil; $0.current?.hasApp = false; $0.current?.hasSource = false; $0.pristine = .init(build: 40, hash: "h40")
        }
        #expect(BootPlan.make(inFlight(.swapping, kind: .openAnyway, damaged)) == [.fail(BootPlan.nothingLeft)])
        #expect(BootPlan.make(inFlight(.swapping, kind: .openAnyway) { $0.target = nil }) == back + [.clearJournal])

        #expect(BootPlan.make(inFlight(.proving, kind: .openAnyway, damaged)) == [.prove(4)], "there is nothing to put in place first")
        #expect(BootPlan.make(inFlight(.proving, kind: .openAnyway) { damaged(&$0); $0.installed = nil }) == [.fail(BootPlan.nothingLeft)])
    }

    @Test func aJournalThatSaysDoneHasNothingToRecover() {
        #expect(BootPlan.make(inFlight(.done)) == [.clearJournal])
    }

    // MARK: While the current version runs

    @Test(arguments: [EditJournal.Phase.editing, .swapping])
    func aRunningVersionIsNeverReplaced(phase: EditJournal.Phase) {
        #expect(BootPlan.make(inFlight(phase) { $0.isLive = true }) == [.restoreSource(.version(3))] + offered)
    }

    @Test func aCorruptJournalWhileTheVersionRunsOnlyRestoresTheSource() {
        var facts = settled
        facts.journal = .corrupt
        facts.isLive = true
        #expect(BootPlan.make(facts) == [.restoreSource(.version(3)), .tell(.requestLost), .clearJournal])
    }

    // MARK: Adopting a first-version install

    @Test func anInstallWithNoJournalBecomesVersionZero() {
        var facts = BootFacts(next: 0, installed: .init(build: 30, isInStore: false), pristine: .init(build: 30, hash: "h30"))
        #expect(BootPlan.make(facts) == [.save(.pristine, as: 0, .child(of: nil))])
        facts.hasStepOneFiles = true
        #expect(BootPlan.make(facts) == [.save(.pristine, as: 0, .child(of: nil)), .forgetStepOne])
    }

    @Test func anInstallWithNoUntouchedCopyIsBuiltAgain() {
        for pristine in [nil, BootFacts.App(build: 31, hash: "h31")] {
            let facts = BootFacts(next: 0, installed: .init(build: 30, isInStore: false), pristine: pristine)
            #expect(BootPlan.make(facts) == [.save(.rebuilt, as: 0, .child(of: nil)), .install(.version(0))])
        }
    }

    @Test func aStepOneEditIsUndoneThenSaved() {
        #expect(BootPlan.make(stepOne(.editing))
                == [.restoreCheckpoint(7), .save(.pristine, as: 0, .child(of: nil))] + offered + [.forgetStepOne])
    }

    @Test func aStepOneSwapGoesBackToItsPreviousBuildWithNoCompile() {
        #expect(BootPlan.make(stepOne(.swapping))
                == [.restoreCheckpoint(7), .save(.stepOnePrevious, as: 0, .child(of: nil)), .install(.version(0))] + offered + [.forgetStepOne])
    }

    @Test func aStepOneSwapWithNoPreviousBuildIsBuiltFromTheRestoredSource() {
        #expect(BootPlan.make(stepOne(.swapping) { $0.stepOnePrevious = nil })
                == [.restoreCheckpoint(7), .save(.rebuilt, as: 0, .child(of: nil)), .install(.version(0))] + offered + [.forgetStepOne])
    }

    @Test func aStepOneJournalThatSaysDoneIsJustAdopted() {
        #expect(BootPlan.make(stepOne(.done)) == [.save(.pristine, as: 0, .child(of: nil)), .clearJournal, .forgetStepOne])
    }

    @Test func aStepOneCheckpointThatIsGoneLeavesTheSourceAndSaysSo() {
        #expect(BootPlan.make(stepOne(.editing) { $0.isCheckpointLost = true })
                == [.tell(.sourceMayBeUnfinished), .save(.pristine, as: 0, .child(of: nil))] + offered + [.forgetStepOne])
    }

    /// The app died after saving version 0 and before clearing the journal.
    @Test(arguments: [(StepOneJournal.Phase.editing, "h30"), (.swapping, "h20")])
    func anAdoptionCutShortFinishesFromTheStore(phase: StepOneJournal.Phase, hash: String) {
        let facts = stepOne(phase) {
            $0.current = .init(number: 0, app: .init(build: hash == "h30" ? 30 : 20, hash: hash))
            $0.next = 1
        }
        let install: [BootStep] = phase == .swapping ? [.install(.version(0))] : []
        #expect(BootPlan.make(facts) == [.restoreSource(.version(0))] + install + offered + [.forgetStepOne])
    }

    @Test func aCorruptStepOneJournalRebuildsTheNewestCheckpoint() {
        let facts = stepOne(.editing) { $0.journal = .corrupt }
        #expect(BootPlan.make(facts) == [.restoreCheckpoint(7), .save(.rebuilt, as: 0, .child(of: nil)), .install(.version(0)),
                                         .tell(.requestLost), .clearJournal, .forgetStepOne])
        let saved = stepOne(.editing) { $0.journal = .corrupt; $0.current = good; $0.next = 4 }
        #expect(BootPlan.make(saved) == back + [.tell(.requestLost), .clearJournal, .forgetStepOne], "and only once")
    }

    @Test func aCorruptStepOneJournalWithNoCheckpointKeepsWhatIsInstalled() {
        let facts = stepOne(.editing) { $0.journal = .corrupt; $0.latestCheckpoint = nil }
        #expect(BootPlan.make(facts) == [.tell(.sourceMayBeUnfinished), .save(.pristine, as: 0, .child(of: nil)), .clearJournal, .forgetStepOne])
    }

    /// The first version of the app was put back for a while and made its own edits.
    @Test func anInstallTheStoreHasNeverSeenIsAddedNotReplaced() {
        var facts = settled
        facts.installed = .init(build: 50, isInStore: false)
        facts.pristine = .init(build: 50, hash: "h50")
        #expect(BootPlan.make(facts) == [.save(.pristine, as: 4, .child(of: 3))])
        let editing = stepOne(.editing) { $0.current = good; $0.next = 4; $0.installed = facts.installed; $0.pristine = facts.pristine }
        #expect(BootPlan.make(editing)
                == [.restoreCheckpoint(7), .save(.pristine, as: 4, .child(of: 3))] + offered + [.forgetStepOne])
    }

    // MARK: When the installed app or the last good version is damaged

    @Test func aMissingInstallComesBackFromTheStore() {
        var facts = settled
        facts.installed = nil
        #expect(BootPlan.make(facts) == back)
        facts.installed = .init(build: 10)
        #expect(BootPlan.make(facts) == back, "another saved version")
    }

    @Test func aLostStateIsWrittenAgain() {
        var facts = settled
        facts.isStateLost = true
        #expect(BootPlan.make(facts) == [.recordCurrent(3)])
    }

    @Test func aDamagedStoredAppIsMendedFromTheUntouchedCopy() {
        var facts = settled
        facts.current?.hasApp = false
        #expect(BootPlan.make(facts) == [.restoreSource(.version(3)), .repair(3, from: .pristine, replacingSource: false)])
        facts.current?.hasSource = false
        #expect(BootPlan.make(facts) == [.repair(3, from: .pristine, replacingSource: true)], "with nothing in flight the project's source is its own")
    }

    @Test func aRecordThatCantBeReadIsMendedFromWhatIsInstalled() {
        var facts = settled
        facts.current = .init(number: 3, app: nil)
        #expect(BootPlan.make(facts) == [.restoreSource(.version(3)), .repair(3, from: .pristine, replacingSource: false)])
    }

    @Test func aDamagedStoredSourceIsReplacedByTheOneOnDiskAndSaidSo() {
        let facts = inFlight(.swapping) { $0.current?.hasSource = false }
        #expect(BootPlan.make(facts) == [.tell(.sourceMayBeUnfinished), .repair(3, from: .stored, replacingSource: true),
                                         .install(.version(3))] + offered)
    }

    /// Its number is past the failed edit's, so the journal can't take it for the edit having been kept.
    @Test func aDamagedAppWithNoOtherCopyIsRebuiltAsANewVersion() {
        let facts = inFlight(.swapping) { $0.current?.hasApp = false; $0.pristine = .init(build: 40, hash: "h40") }
        #expect(BootPlan.make(facts) == [.restoreSource(.version(3)), .save(.rebuilt, as: 5, .replacement(of: 3)),
                                         .install(.version(5))] + offered)
    }

    @Test func withNeitherAppNorSourceNothingIsTouched() {
        let broken: (inout BootFacts) -> Void = {
            $0.current?.hasApp = false
            $0.current?.hasSource = false
            $0.pristine = .init(build: 40, hash: "h40")
        }
        for facts in [inFlight(.swapping, broken), inFlight(.swapping) { $0.current = nil }] {
            let plan = BootPlan.make(facts)
            guard plan.count == 1, case .fail? = plan.first else { Issue.record("\(plan)"); continue }
        }
    }

    @Test func undoingAnEditWhileTheVersionRunsNeverCompiles() {
        let facts = inFlight(.editing) { $0.isLive = true; $0.current?.hasApp = false; $0.pristine = nil }
        #expect(BootPlan.make(facts) == [.restoreSource(.version(3))] + offered)
    }
}

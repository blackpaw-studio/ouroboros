// SPDX-License-Identifier: Apache-2.0
@testable import AgentKit
import Testing
import Foundation
@testable import EditRunKit

/// A reset that has to build the original, on a real disk.
@MainActor @Suite struct ResetDriverTests {
    typealias Host = SwapTestHost
    private static let typed = "1+1, 2+2"
    private static let waiting = "add a square key"

    /// Versions 0 to 2 with 2 open, something typed, and a request from an earlier run that waits to be sent again.
    private func calculator() throws -> Host {
        let host = try Host(versions: 3)
        try host.files.setTape(Self.typed)
        host.kept.text = Self.waiting
        return host
    }

    private func expectUnchanged(_ host: Host, _ location: SourceLocation = #_sourceLocation) throws {
        #expect(host.current == 2 && host.installed == "two", sourceLocation: location)
        #expect(try host.source() == "source 2" && host.files.tape() == Self.typed, sourceLocation: location)
        #expect(host.files.store.listed().map(\.number) == [0, 1, 2], sourceLocation: location)
        #expect(host.offered.isEmpty && host.kept.text == Self.waiting, sourceLocation: location)
        try host.expectAgreement(location)
    }

    private func expectReset(_ host: Host, _ location: SourceLocation = #_sourceLocation) throws {
        #expect(host.current == 3 && host.installed == "original", sourceLocation: location)
        #expect(try host.source() == Host.seedText && host.files.tape() == Self.typed, sourceLocation: location)
        let made = host.files.store.listed().last
        #expect(made?.request == "Original calculator" && made?.record.parent == 2, sourceLocation: location)
        #expect(host.files.store.original(matching: try host.seed()) == 3, sourceLocation: location)
        #expect(host.files.store.listed().count == 4, sourceLocation: location)
        #expect(host.offered.isEmpty && host.kept.text == Self.waiting, sourceLocation: location)
        try host.expectAgreement(location)
    }

    // MARK: Its course

    @Test func itOpensTheOriginalAndKeepsTheTapeAndEveryVersion() async throws {
        let host = try calculator()
        let id = try await host.resetReadyToSwap()
        #expect(await host.swapToOriginal(id) == .swapped)
        #expect(host.log == ["capture", "cover", "launch original(swapping)"] && host.session.phase == .idle)
        try expectReset(host)

        let back = try #require(host.files.store.goBackTarget(checked: nil))
        #expect(await host.go(to: back) == .swapped)
        #expect(back == 2 && host.installed == "two", "a hold goes to the version it was reset from")
        #expect(try host.files.tape() == Self.typed)
        #expect(await host.go(to: 3) == .swapped, "from now on it is opened like any version")
        try expectReset(host)
    }

    @Test func goingBackDuringItsCheckUndoesIt() async throws {
        let host = try calculator()
        let id = try await host.resetReadyToSwap()
        host.checksRun = false
        let swap = Task { await host.driver.swap(to: "original", edit: id, isOriginal: true) }
        await host.wait { host.driver.state.isChecking }
        await host.idle()
        #expect(await host.go(to: 2) == .swapped)
        #expect(await host.value(of: swap) == .undone)
        #expect(host.session.phase == .idle)
        try expectUnchanged(host)
    }

    @Test func aCrashUndoesItWithNoRepair() async throws {
        let host = try calculator()
        let id = try await host.resetReadyToSwap()
        host.guests[2] = .crashes
        guard case .failed = await host.swapToOriginal(id) else { Issue.record("it wasn't undone"); return }
        #expect(host.session.phase == .failed(.swapFailed) && host.session.isReset)
        try expectUnchanged(host)
        #expect(host.apply(.retry) == [.beginReset(host.session.editID)])
    }

    @Test func aFailedBuildPutsTheSourceBack() async throws {
        let host = try calculator()
        #expect(await host.open())
        _ = host.apply(.reset)
        let id = host.session.editID
        #expect(try await host.driver.beginReset(id, to: host.seed()))
        #expect(try host.source() == Host.seedText)
        #expect(host.apply(.agentEnded(id, .failedBuilds([]), sourceChanged: false)) == [.restoreSource(id)])
        await host.driver.restoreSource(id)
        #expect(host.session.phase == .failed(.didNotBuild))
        try expectUnchanged(host)
    }

    @Test func aRequestThatFailedInThisRunIsOfferedOnceTheOriginalIsOpen() async throws {
        let host = try calculator()
        #expect(await host.open())
        _ = host.apply(.submit("add a tip key"))
        try host.disk.journal.begin(prompt: "add a tip key")
        _ = host.apply(.agentEnded(host.session.editID, .cancelled, sourceChanged: false))
        await host.driver.restoreSource(host.session.editID)
        #expect(host.session.phase == .failed(.interrupted) && host.kept.text == "add a tip key")

        #expect(try await host.swapToOriginal(host.resetReadyToSwap()) == .swapped)
        #expect(host.session.phase == .failed(.interrupted) && host.session.prompt == "add a tip key" && host.kept.text == "add a tip key")
        #expect(host.current == 3)
    }

    // MARK: Beginning

    /// What a fresh install has: nothing an edit added is compiled into it.
    @Test func beginningPutsTheWholeSeedInPlace() async throws {
        let host = try calculator()
        let files = host.files.files, project = files.project.id, folder = files.projects.directory(project)
        _ = try files.projects.addFile(project, name: "Tip.swift", contents: "let tip = 1")
        try files.projects.setBuildSettings(project, BuildSettings(swiftMode: .six, customFlags: ["TIP"], sdkVersion: "26.5"))
        try files.put("{}", at: "Packages.resolved", in: folder)
        try files.put("picture", at: "Assets/tip.png", in: folder)
        try files.put("remember", at: "agent/notes.md", in: folder)
        try files.store.saveCandidate(files.draft(build: 12, parent: 2))
        try files.store.promote(as: 3)
        #expect(await host.open())

        _ = host.apply(.reset)
        #expect(await host.driver.beginReset(host.session.editID, to: CalculatorSeed(files: [.init(name: "ContentView.swift", contents: Host.seedText)])))
        let now = try files.projects.load(project)
        #expect(now.fileOrder == ["ContentView.swift"] && now.assetOrder.isEmpty && now.bundleID == files.project.bundleID)
        #expect(now.build == BuildSettings(sdkVersion: "26.5"), "the SDK is the one that is known to be here")
        for gone in ["Tip.swift", "Packages.resolved", "Assets/tip.png", "agent/notes.md"] { #expect(!isOnDisk(folder.appendingPathComponent(gone)), "\(gone)") }
        #expect(files.leftovers().isEmpty)

        _ = host.apply(.agentEnded(host.session.editID, .failedBuilds([]), sourceChanged: false))
        await host.driver.restoreSource(host.session.editID)
        #expect(try files.projects.load(project).build.customFlags == ["TIP"] && isOnDisk(folder.appendingPathComponent("Assets/tip.png")), "undoing it brings all of that back")
        try host.expectAgreement()
    }

    /// What is built has no packages, so nothing is fetched for it. The version it was reset from keeps its own.
    @Test func itDropsThePackagesAndSaysNothingCameFromOutside() async throws {
        let host = try calculator(), files = host.files.files
        let resolved = PackagesResolved(requirements: [.init(url: "https://github.com/a/b", version: "from: 1.0.0")],
                                        pins: [.init(url: "https://github.com/a/b", tag: "1.0.0", commit: "c")])
        try resolved.save(to: files.projects.directory(files.project.id))
        let outside = OutsideContent(packages: [.init(name: "a/b", version: "1.0.0", host: "github.com", isDependency: false)], pages: [], downloads: [],
                                     startsUsingWeb: false)
        try files.store.saveCandidate(VersionDraft(prompt: "p", summary: "s", date: Date(), parent: 2, app: files.makeApp(build: 12), outside: outside))
        try files.store.promote(as: 3)

        #expect(try await host.swapToOriginal(host.resetReadyToSwap()) == .swapped)
        #expect(try PackagesResolved.load(from: files.projects.directory(files.project.id)).pins.isEmpty && !host.disk.journal.usesOutsideContent())
        let made = files.store.listed().suffix(2).map(\.record)
        #expect(made.map(\.isOriginal) == [nil, true] && made.map(\.outside) == [outside, nil])
    }

    @Test func withNoRoomItDoesNotStart() async throws {
        let host = try calculator()
        var io = EditJournalIO.live
        io.freeSpace = { _ in 1_000 }
        host.start(journalIO: io)
        #expect(await host.open())
        _ = host.apply(.reset)
        #expect(try await host.driver.beginReset(host.session.editID, to: host.seed()) == false)
        guard case .failed(.couldNotStart(let reason)) = host.session.phase else { Issue.record("\(host.session.phase)"); return }
        #expect(PlainReason.words(for: reason)?.contains("free space") == true)
        try expectUnchanged(host)
    }

    @Test func aSeedThatCantBePutInPlaceIsUndone() async throws {
        let host = try calculator()
        #expect(await host.open())
        _ = host.apply(.reset)
        #expect(await host.driver.beginReset(host.session.editID, to: CalculatorSeed(files: [.init(name: "../Bad.swift", contents: "")])) == false)
        guard case .failed(.buildUnavailable) = host.session.phase else { Issue.record("\(host.session.phase)"); return }
        try expectUnchanged(host)
    }

    /// The saved copy of the running version went bad. It is mended first, as before an edit, and Retry then works.
    @Test func withoutAWholeVersionToGoBackToItIsMendedFirst() async throws {
        let host = try Host()
        #expect(await host.open())
        try host.loseStoredApp()
        _ = host.apply(.reset)
        #expect(try await host.driver.beginReset(host.session.editID, to: host.seed()) == false)
        guard case .failed(.couldNotStart) = host.session.phase else { Issue.record("\(host.session.phase)"); return }
        try host.expectAgreement()
        _ = host.apply(.retry)
        #expect(try await host.driver.beginReset(host.session.editID, to: host.seed()))
    }

    /// A Cancel that came in between has the last word.
    @Test func cancelledBeforeItBeganChangesNothing() async throws {
        let host = try calculator()
        #expect(await host.open())
        _ = host.apply(.reset)
        let id = host.session.editID
        #expect(host.apply(.cancel) == [.cancelAgent(id)])
        #expect(try await host.driver.beginReset(id, to: host.seed()))
        #expect(host.apply(.agentEnded(id, .cancelled, sourceChanged: false)) == [.restoreSource(id)])
        await host.driver.restoreSource(id)
        #expect(host.session.phase == .idle)
        try expectUnchanged(host)
    }

    // MARK: The app is killed

    enum Stage: CaseIterable { case building, waitingForTheSwap, saved, installed, inTheCheck, saving }

    private func begin(_ disk: CalculatorDisk, _ seed: CalculatorSeed) throws {
        try disk.journal.begin(prompt: "")
        try disk.versions.putOriginalInPlace(seed)
    }

    /// Leaves the disk as a kill at `stage` does, and starts a new process.
    private func killed(at stage: Stage) async throws -> Host {
        let host = try calculator(), disk = host.disk
        try begin(disk, try host.seed())
        if [.building, .waitingForTheSwap].contains(stage) { host.restart(); return host }
        try disk.recordSwap(to: host.files.files.makeApp(build: Host.builds["original"]!), summary: "", isOriginal: true)
        try disk.saveDataBeforeFirstLaunch()
        if stage != .saved { try host.installBuild("original") }
        if [.inTheCheck, .saving].contains(stage) { try disk.journal.markProving() }
        if stage == .saving { try disk.versions.promote(as: 3) }
        host.restart()
        return host
    }

    @Test(arguments: [Stage.building, .waitingForTheSwap, .saved, .installed])
    func killedBeforeItsCheckItIsUndoneAndNothingIsOffered(stage: Stage) async throws {
        let host = try await killed(at: stage)
        #expect(await host.driver.recoverAtBoot() == .ready(interruptedPrompt: nil))
        #expect(await host.open())
        #expect(host.launches == ["launch two(none)"])
        try expectUnchanged(host)
        #expect(!host.hasCandidate)
    }

    @Test func killedInItsCheckItIsCheckedAgainAndKept() async throws {
        let host = try await killed(at: .inTheCheck)
        #expect(await host.driver.recoverAtBoot() == .ready(interruptedPrompt: nil))
        #expect(host.driver.isRecheck && host.current == 2)
        #expect(await host.open())
        #expect(host.launches == ["launch original(proving)"], "\(host.log)")
        try expectReset(host)
    }

    @Test func killedInItsCheckAndFailingTheNextItIsUndone() async throws {
        let host = try await killed(at: .inTheCheck)
        host.guests[1] = .crashes
        _ = await host.driver.recoverAtBoot()
        #expect(await host.open())
        try expectUnchanged(host)
    }

    @Test func killedWhileItWasSavedItIsFinished() async throws {
        let host = try await killed(at: .saving)
        #expect(await host.driver.recoverAtBoot() == .ready(interruptedPrompt: nil))
        #expect(await host.open())
        #expect(host.launches == ["launch original(none)"])
        try expectReset(host)
    }

    /// What was opened anyway is the original here, not a change somebody asked for, so the request that waits isn't done.
    @Test func openedAnywayItDoesNotPassForTheRequest() async throws {
        let host = try calculator()
        host.rebuildFails = true
        try begin(host.disk, try host.seed())
        try host.disk.recordSwap(to: host.files.files.makeApp(build: Host.builds["original"]!), summary: "", isOriginal: true)
        try host.installBuild("original")
        try host.files.files.spoilApp(of: 2)
        host.restart()
        guard case .failed = await host.driver.recoverAtBoot() else { Issue.record("it recovered"); return }
        #expect(await host.openAnyway())
        #expect(host.kept.text == Self.waiting && host.driver.recoveryNotice != .changeKept)
        #expect(host.files.store.listed().last?.request == "Original calculator")
    }
}

extension RecoveryRunTests {
    /// A whole reset, dying at every disk step it makes, then reopened. It ends as it was or with the original current, on
    /// the same tape, and nothing is ever offered.
    @Test func dyingAnywhereInAResetEndsAtOneVersionOrTheOther() async throws {
        var ends: Set<Int> = []
        try await dyingAtEveryStep({ try $0.withVersions() }) { f, dying, steps in
            let disk = f.disk(dying), offered = Box<[String]>([]), rebuilds = Box(0)
            try? {
                try disk.journal.begin(prompt: "")
                try disk.versions.putOriginalInPlace(f.files.seed("the original"))
                try disk.recordSwap(to: f.files.makeApp(build: 14), summary: "", isOriginal: true)
                try disk.saveDataBeforeFirstLaunch()
                try disk.installation.install(f.files.makeApp(build: 14))
                try disk.journal.markProving()
                try disk.keepVersionInFlight()
            }()
            if dying.died, steps % 3 == 0 { _ = await reopen(f, DyingDisk(stepsBeforeDeath: steps / 3), offered: offered, rebuilds: rebuilds) }
            guard case .ready = await reopen(f, offered: offered, rebuilds: rebuilds) else { Issue.record("failed after \(steps)"); return }
            let end = try #require(f.store.current(installedBuild: nil))
            ends.insert(end)
            let row = end == 3 ? Row(name: "as it was", setUp: { _ in })
                : Row(name: "reset", setUp: { _ in }, version: 4, build: 14, source: "the original", count: 5)
            try expectAgreement(f, row, "after \(steps)")
            #expect(offered.value.isEmpty && rebuilds.value == 0, "after \(steps)")
        }
        #expect(ends == [3, 4])
    }
}

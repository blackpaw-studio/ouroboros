// SPDX-License-Identifier: Apache-2.0
import AgentKit
import Foundation

/// Everything on disk that has to agree: the project's source, the installed calculator, the saved versions and the
/// journal. `state.json`, in the version store, names the last good version, and nothing else does.
///
/// Every call does disk work. Make them one at a time, off the main thread.
public struct CalculatorDisk: Sendable {
    public let versions: VersionStore
    public let journal: EditJournalStore
    let installation: CalculatorInstallation
    private let now: @Sendable () -> Date

    public init(versions: VersionStore, journal: EditJournalStore, installation: CalculatorInstallation,
                now: @escaping @Sendable () -> Date = { Date() }) {
        self.versions = versions; self.journal = journal; self.installation = installation; self.now = now
    }

    private var checkpoints: AgentSnapshotStore { versions.snapshots }

    // MARK: A swap

    /// Saves the new build and the project's source as the candidate, then marks the journal. Nothing may be installed
    /// before this has returned.
    func recordSwap(to app: URL, summary: String, isOriginal: Bool = false, outside: OutsideContent? = nil) throws {
        guard let edit = journal.read() else { throw EditJournalError.noJournal }
        try keepFailedData()   // an earlier failed version may have had to stay
        try versions.saveCandidate(VersionDraft(prompt: edit.prompt, summary: summary, date: now(),
                                                parent: versions.current(installedBuild: nil), app: app, isOriginal: isOriginal, outside: outside))
        try journal.markSwapping()
    }

    /// Copies the saved data into the candidate. Call it once the old guest has stopped, before the new build is
    /// installed. A second launch of the same build keeps the first copy, since the new version may have run by then.
    func saveDataBeforeFirstLaunch() throws {
        guard versions.data(for: .candidate) == nil, let container = try installation.state().container,
              DiskEntry.kind(container) != nil else { return }
        try versions.saveData(from: container)
    }

    /// Puts the last good version's app back so it can be used while the agent repairs the source of the one that failed, which
    /// stays. So does the candidate, to tell whether the repair changed anything. Call it once the guest has stopped. If it
    /// throws, or the app dies in it, the edit has to be undone.
    func bringBackForRepair() throws {
        try journal.markFailed()
        guard let current = versions.current(installedBuild: nil), versions.condition(of: .version(current)).isUsable else {
            throw EditJournalError.noGoodVersion
        }
        try installation.install(versions.app(for: .version(current)))
        try journal.beginRepair()
    }

    /// Makes the version in flight the current one and clears the journal. Repeatable. Returns what to tell the person, if
    /// anything.
    @discardableResult
    func keepVersionInFlight() throws -> RecoveryNotice? {
        let number: Int
        var notice: RecoveryNotice?
        switch try journal.contents() {
        case .none, .stepOne: return nil
        case .inFlight(let change) where change.phase == .done: return nil
        case .inFlight(let change) where change.kind == .openAnyway: return try keepInstalled()
        case .inFlight(let change):
            number = change.target
            notice = change.replacedData == nil ? nil : .usingEarlierData
            // Only so that a death before the next line opens it again. It is being kept either way.
            try? journal.markProving()
        case .corrupt: number = try versions.nextNumber()
        }
        switch versions.location(of: number) {
        case .saved?: try versions.setCurrent(number)
        case .unfinished?: try versions.promote(as: number)
        case nil: throw VersionStoreError.notFound(.version(number))
        }
        try journal.clear()
        return notice
    }

    /// Removes a new version that failed, once the last good version has drawn, and ends its claim to other copies. Its data copy moves to `replacedData`: it is
    /// the newest one that version is known to work with, and the failed one may have changed the container. When that
    /// can't be done the failed version stays, for the next call or the next edit.
    func dropFailedVersion() {
        guard case .none? = try? journal.contents(), (try? keepFailedData()) != nil else { return }
        try? versions.discardCandidate()
        versions.replacedData.settle()
        versions.replacedData.prune()
    }

    private func keepFailedData(usedBy user: Int? = nil) throws {
        try versions.keepFailedData(unlessIn: installation.state().container, usedBy: user)
    }

    // MARK: Recovery

    /// Boot only, before anything else.
    func sweep() { versions.sweep() }

    /// What a recovery found out that looking didn't show.
    struct Damage: Equatable {
        var sources: [VersionPlace] = []
        var isCheckpointLost = false
    }

    /// `hasDrawn`: whether the version in flight has, for when the journal couldn't be told.
    func facts(isLive: Bool, damage: Damage = Damage(), hasDrawn: Bool = false, endedAway: Bool = false) throws -> BootFacts {
        let state = try installation.state()
        let journal = try journal.contents(), next = try versions.nextNumber()
        func saved(_ number: Int) -> BootFacts.Saved {
            let found = versions.condition(of: .version(number))
            return BootFacts.Saved(number: number, app: found.record.map { .init(build: $0.buildNumber, hash: $0.executableHash) },
                                   hasApp: found.hasApp, hasSource: found.hasSource && !damage.sources.contains(.version(number)))
        }
        var facts = BootFacts(journal: journal, current: current(journal, installedBuild: state.build).map(saved), next: next,
                              pristine: state.pristine.flatMap(app(at:)))
        facts.isStateLost = versions.state() == nil
        facts.isLive = isLive
        facts.endedAway = endedAway
        facts.hasDrawn = hasDrawn
        if case .inFlight(let change) = journal, change.didDraw { facts.hasDrawn = true }
        facts.target = target(of: journal, damage)
        if state.isInstalled {
            let isCurrent = facts.current?.app.map { $0.build == state.build } ?? false
            facts.installed = .init(build: state.build, isInStore: isCurrent || facts.target?.build == state.build
                                    || state.build.flatMap(versions.version(ofBuild:)) != nil)
        }
        facts.stepOnePrevious = state.stepOnePrevious.flatMap(app(at:))
        facts.latestCheckpoint = checkpoints.latestAgent()
        facts.isCheckpointLost = damage.isCheckpointLost
        facts.hasStepOneFiles = state.stepOnePrevious != nil || facts.latestCheckpoint != nil
        return facts
    }

    /// With `state.json` lost, what is installed may be the version being gone back to, so the journal is asked first.
    private func current(_ journal: BootFacts.Journal, installedBuild: Int?) -> Int? {
        if versions.state() == nil, case .inFlight(let change) = journal, change.phase != .done, let previous = change.previous,
           versions.record(for: .version(previous)) != nil { return previous }
        return versions.current(installedBuild: installedBuild)
    }

    private func app(at url: URL) -> BootFacts.App? {
        versions.inspect(url).map { .init(build: $0.buildNumber, hash: $0.executableHash) }
    }

    private func target(of journal: BootFacts.Journal, _ damage: Damage) -> BootFacts.Target? {
        guard case .inFlight(let change) = journal, let location = versions.location(of: change.target) else { return nil }
        let place = switch location {
        case .saved: VersionPlace.version(change.target)
        case .unfinished(let place): place
        }
        let found = versions.condition(of: place)
        return .init(place: place, build: found.record?.buildNumber,
                     isUsable: found.isUsable && !damage.sources.contains(place))
    }

    /// Carries out one step that is disk work alone. `rebuilt` is the build for `.save(.rebuilt, …)`. Returns what to tell
    /// the person, if anything.
    @discardableResult
    func perform(_ step: BootStep, rebuilt: URL? = nil) throws -> RecoveryNotice? {
        switch step {
        case .recordCurrent(let number): try versions.setCurrent(number)
        case .restoreSource(let place): try versions.restoreSource(place)
        case .restoreCheckpoint(let id): try checkpoints.restoreExactly(id: id)
        case .putBackData(let stamp):
            guard let container = try installation.state().container else { return .earlierDataKept }
            if try versions.replacedData.putBack(stamp, into: container) == .unsure { return .earlierDataKept }
        case .giveUpOnOtherData:
            versions.replacedData.settle()
            if (try? keepFailedData()) != nil { try? versions.discardCandidate() }
        case .repair(let number, let origin, let replacingSource):
            try versions.repair(number, with: draft(origin, rebuilt, .child(of: nil), number), replacingSource: replacingSource)
        case .save(let origin, let number, let lineage):
            // A failed version may still be where this one is saved. A replacement goes on with the data of the version it
            // replaces; any other save leaves that data to the version it belonged to.
            if case .replacement = lineage { try keepFailedData(usedBy: number) } else { try keepFailedData() }
            try versions.saveCandidate(draft(origin, rebuilt, lineage, number))
            try versions.promote(as: number)
        case .install(let place): try installation.install(versions.app(for: place))
        case .clearJournal: try journal.clear()
        case .forgetStepOne:
            // Leftovers only: the next boot tries again.
            try? installation.removeStepOnePrevious()
            try? checkpoints.removeAll()
        case .tell(let notice): return notice
        case .offer, .prove, .fail: break
        }
        return nil
    }

    private func draft(_ origin: BootStep.AppOrigin, _ rebuilt: URL?, _ lineage: BootStep.Lineage, _ number: Int) throws -> VersionDraft {
        let state = try installation.state()
        let app: URL? = switch origin {
        case .stored: versions.appURL(in: versions.entry(.version(number)))
        case .pristine: state.pristine
        case .stepOnePrevious: state.stepOnePrevious
        case .rebuilt: rebuilt
        }
        guard let app else { throw VersionStoreError.unusableApp }
        switch lineage {
        case .child(let parent):
            // What the earlier install left is cleared only after this, so a save that is repeated finds it again.
            return VersionDraft(prompt: "", summary: "", date: now(), parent: parent, app: app,
                                isAdopted: state.stepOnePrevious != nil || checkpoints.latestAgent() != nil,
                                isOriginal: origin == .pristine && installedNewVersion()?.isOriginal == true)
        case .replacement(let old):
            let record = versions.readableRecord(for: .version(old))
            return VersionDraft(prompt: record?.prompt ?? "", summary: record?.summary ?? "", date: now(), parent: record?.parent, app: app,
                                isOriginal: record?.isOriginal == true, outside: record?.outside)
        }
    }
}

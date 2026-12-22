// SPDX-License-Identifier: Apache-2.0
import Foundation

/// What the disk looks like when the app opens, or when an edit has to be undone. `CalculatorDisk.facts` reads it.
public struct BootFacts: Equatable, Sendable {
    public enum Journal: Equatable, Sendable {
        case none
        case inFlight(EditJournal)
        /// Written by the app before it kept versions.
        case stepOne(StepOneJournal)
        /// The file is there but isn't a journal, so how far the change got is unknown.
        case corrupt
    }

    /// An untouched, unsigned build.
    public struct App: Equatable, Sendable {
        public var build: Int?
        public var hash: String

        public init(build: Int?, hash: String) { self.build = build; self.hash = hash }
    }

    /// What is left of a saved version.
    public struct Saved: Equatable, Sendable {
        public var number: Int
        /// What its record says; nil when the record can't be read.
        public var app: App?
        /// The stored app is the one the record names.
        public var hasApp: Bool
        public var hasSource: Bool
        public var isUsable: Bool { hasApp && hasSource }

        public init(number: Int, app: App?, hasApp: Bool = true, hasSource: Bool = true) {
            self.number = number; self.app = app; self.hasApp = hasApp && app != nil; self.hasSource = hasSource
        }
    }

    /// The version the journal names.
    public struct Target: Equatable, Sendable {
        public var place: VersionPlace
        public var build: Int?
        public var isUsable: Bool

        public init(place: VersionPlace, build: Int?, isUsable: Bool = true) {
            self.place = place; self.build = build; self.isUsable = isUsable
        }
    }

    public struct Installed: Equatable, Sendable {
        public var build: Int?
        /// A usable version, or the one in flight, has this build number.
        public var isInStore: Bool

        public init(build: Int?, isInStore: Bool = true) { self.build = build; self.isInStore = isInStore }
    }

    public var journal: Journal
    /// The last good version; nil when none was ever saved, or none is left.
    public var current: Saved?
    /// `state.json` couldn't be read, so `current` was worked out.
    public var isStateLost = false
    /// The number the next version gets.
    public var next: Int
    public var target: Target?
    /// What LiveContainer would launch. Nil when there is none, as when a death interrupted an install.
    public var installed: Installed?
    /// The untouched copy of the last build that was installed.
    public var pristine: App?
    /// The last good version is running, so it is installed and must not be replaced.
    public var isLive = false
    /// The last process ended while the app was away, so what it ran isn't to blame for that.
    public var endedAway = false
    /// The version in flight has drawn, so something may have been typed in it.
    public var hasDrawn = false

    // Left by the app before it kept versions.
    /// Its copy of the build from before the last swap.
    public var stepOnePrevious: App?
    public var latestCheckpoint: Int?
    /// The checkpoint to restore turned out to be missing or damaged.
    public var isCheckpointLost = false
    public var hasStepOneFiles = false

    public init(journal: Journal = .none, current: Saved? = nil, next: Int = 0, target: Target? = nil,
                installed: Installed? = nil, pristine: App? = nil) {
        self.journal = journal; self.current = current; self.next = next; self.target = target
        self.installed = installed; self.pristine = pristine
    }
}

/// Something the person should be told after a recovery that couldn't put everything back exactly.
public enum RecoveryNotice: Equatable, Sendable {
    /// No good copy of the source was left, so the one on disk stays, perhaps with part of the change in it.
    case sourceMayBeUnfinished
    /// The journal couldn't be read, so the change was undone and what was asked for is gone.
    case requestLost
    /// The data from before going back couldn't be put back by itself. It is kept in `replaced-data`.
    case earlierDataKept
    /// The version wouldn't start on the data as it was, so it runs on an older copy. The other is in `replaced-data`.
    case usingEarlierData
    /// The version that was undone had run on other data, and what was typed in it went with it. It is in `replaced-data`.
    case entriesSetAside
    /// What was opened anyway has the last change in it, and is saved now.
    case changeKept
    /// The app died while a new version was checked, and the version didn't last through its second check.
    case stoppedInCheck
}

/// One step of a recovery. Each can be repeated, and a death between any two leaves facts that lead to the same end.
public enum BootStep: Equatable, Sendable {
    public enum AppOrigin: Equatable, Sendable {
        /// The version's own stored app, when only its source is damaged.
        case stored
        case pristine
        case stepOnePrevious
        /// A build of the project's source as it is now. The only step that compiles.
        case rebuilt
    }

    public enum Lineage: Equatable, Sendable {
        case child(of: Int?)
        /// Takes the place of a version too damaged to mend: the same request, made from the same version.
        case replacement(of: Int)
    }

    /// Write `state.json` again from what was worked out.
    case recordCurrent(Int)
    case restoreSource(VersionPlace)
    case restoreCheckpoint(Int)
    case putBackData(Int)
    /// The last good version got the data from before a change, and that didn't help. Without this it would get it again
    /// each time it doesn't start, also if that takes the whole app down.
    case giveUpOnOtherData
    case repair(Int, from: AppOrigin, replacingSource: Bool)
    /// Save the app with the project's source as a new version, and make it the current one.
    case save(AppOrigin, as: Int, Lineage)
    case install(VersionPlace)
    /// What was asked for, to offer again. Never to run.
    case offer(String)
    case tell(RecoveryNotice)
    case clearJournal
    case forgetStepOne
    /// The version in flight had drawn: open it as one that still has to show it works, once (`recheckLimit`).
    case prove(Int)
    /// Nothing on disk can be relied on. The journal stays.
    case fail(String)
}

/// What to do about what was found on reopening, as a pure value. `state.json` names the last good version, so recovery
/// means making the project's source and the installed app match it. The journal only says what was in flight.
///
/// The journal is cleared last, and only once everything matches. After the steps the installed version is opened.
public enum BootPlan {
    static let nothingLeft = "The saved copy of your calculator is damaged."
    /// How often a version is checked again after the app went down during its check. One that did that twice is undone.
    static let recheckLimit = 1

    public static func make(_ facts: BootFacts) -> [BootStep] {
        let steps = switch facts.journal {
        case .none: settle(facts)
        case .inFlight(let change): recover(change, facts)
        case .stepOne(let old): adopt(old, facts)
        case .corrupt: recoverUnknown(facts)
        }
        let isUndecided = steps.contains { if case .prove = $0 { true } else if case .fail = $0 { true } else { false } }
        let isSaved = facts.current != nil || steps.contains { if case .save = $0 { true } else { false } }
        return record(facts) + steps + (facts.hasStepOneFiles && isSaved && !isUndecided ? [.forgetStepOne] : [])
    }

    private static func record(_ facts: BootFacts) -> [BootStep] {
        guard facts.isStateLost, let current = facts.current, current.isUsable else { return [] }
        return [.recordCurrent(current.number)]
    }

    // MARK: Nothing in flight

    /// The project's source belongs to what is installed.
    private static func settle(_ facts: BootFacts) -> [BootStep] {
        guard let current = facts.current else {
            return facts.installed == nil ? [] : saveInstalled(facts)
        }
        let isInstalled = facts.isLive || facts.isInstalled(current)
        if current.isUsable, isInstalled { return [] }
        if !isInstalled, facts.installed?.isInStore == false, facts.isPristineInstalled { return saveInstalled(facts) }
        return bringBack(current, facts, isSourceIts: true, isInstalled: isInstalled)
    }

    /// Adds what is installed to the store. It is the newest version even when the store has others: the app from before
    /// versions was used in between, and made its own edits.
    private static func saveInstalled(_ facts: BootFacts) -> [BootStep] {
        save(facts.isPristineInstalled ? .pristine : .rebuilt, facts)
    }

    private static func save(_ origin: BootStep.AppOrigin, _ facts: BootFacts) -> [BootStep] {
        let isInstalled = origin == .pristine && facts.installed != nil
        return [.save(origin, as: facts.next, .child(of: facts.current?.number))] + (isInstalled ? [] : [.install(.version(facts.next))])
    }

    // MARK: A change in flight

    private static func recover(_ change: EditJournal, _ facts: BootFacts) -> [BootStep] {
        switch change.phase {
        case .done:
            return settle(facts) + [.clearJournal]
        case .swapping where change.isFinished(facts), .proving where change.isFinished(facts):
            return settle(facts) + (change.replacedData == nil ? [] : [.tell(.usingEarlierData)]) + [.clearJournal]
        case .proving where change.recheckCount < recheckLimit || facts.endedAway:
            // It was never saved, so it is only what is installed.
            if change.kind == .openAnyway { return facts.installed == nil ? undo(change, facts) : [.prove(change.target)] }
            guard let target = facts.target, target.isUsable else { return undo(change, facts) }
            let isInstalled = facts.installed.map { $0.build == target.build } ?? false
            return [.restoreSource(target.place)] + (isInstalled ? [] : [.install(target.place)]) + [.prove(change.target)]
        case .editing, .swapping, .proving:
            return undo(change, facts)
        }
    }

    private static func undo(_ change: EditJournal, _ facts: BootFacts) -> [BootStep] {
        let end = offer(change.kind == .edit ? change.prompt : "") + (change.kind == .retryData ? [.giveUpOnOtherData] : []) + [.clearJournal]
        guard let current = facts.current else {
            // The installed app is still the last good version if the swap never began.
            return change.phase == .editing && facts.installed != nil
                ? [.tell(.sourceMayBeUnfinished)] + saveInstalled(facts) + end : [.fail(nothingLeft)]
        }
        let steps = bringBack(current, facts, isSourceIts: false,
                              isInstalled: facts.isLive || change.phase == .editing && facts.isInstalled(current),
                              replacement: max(facts.next, change.target + 1))
        return steps.contains { if case .fail = $0 { true } else { false } } ? steps : data(change, facts) + steps + end
    }

    /// Only an exchange is undone. Otherwise the data stays as it is: the copy from before has nothing that was typed since.
    private static func data(_ change: EditJournal, _ facts: BootFacts) -> [BootStep] {
        guard change.replacedData != nil, let kept = change.keptData else { return [] }
        return [.putBackData(kept)] + (facts.hasDrawn ? [.tell(.entriesSetAside)] : [])
    }

    private static func offer(_ prompt: String) -> [BootStep] { prompt.isEmpty ? [] : [.offer(prompt)] }

    /// The journal can't be read, so whether anything was installed is unknown: both are put back.
    private static func recoverUnknown(_ facts: BootFacts) -> [BootStep] {
        let end: [BootStep] = [.tell(.requestLost), .clearJournal]
        if let current = facts.current {
            let steps = bringBack(current, facts, isSourceIts: false, isInstalled: facts.isLive)
            return steps.contains { if case .fail = $0 { true } else { false } } ? steps : steps + end
        }
        // Before versions an edit took a checkpoint just before it wrote its journal, so the newest one is that edit's.
        // Which build it belongs to is unknown.
        if let checkpoint = facts.latestCheckpoint, !facts.isCheckpointLost {
            return [.restoreCheckpoint(checkpoint)] + save(.rebuilt, facts) + end
        }
        return facts.installed == nil ? end : [.tell(.sourceMayBeUnfinished)] + saveInstalled(facts) + [.clearJournal]
    }

    // MARK: The last good version

    /// Makes the source and the installed app those of `current`, mending it first if it is damaged. `isSourceIts`: the
    /// project's source is already known to be its own.
    private static func bringBack(_ current: BootFacts.Saved, _ facts: BootFacts, isSourceIts: Bool, isInstalled: Bool,
                                  replacement: Int? = nil) -> [BootStep] {
        let place = VersionPlace.version(current.number)
        let source: [BootStep] = current.hasSource ? [.restoreSource(place)] : isSourceIts ? [] : [.tell(.sourceMayBeUnfinished)]
        let install: [BootStep] = isInstalled ? [] : [.install(place)]
        if current.isUsable { return source + install }
        if current.hasApp { return source + [.repair(current.number, from: .stored, replacingSource: true)] + install }
        if facts.isPristine(of: current, isInstalled: isInstalled) {
            return source + [.repair(current.number, from: .pristine, replacingSource: !current.hasSource)] + install
        }
        // A new build would have to be installed, and the running version has nothing over it. Edits stay closed until the
        // next boot, because `EditJournalStore.begin` refuses.
        if facts.isLive { return isSourceIts ? [.fail(nothingLeft)] : source }
        guard current.hasSource || isSourceIts else { return [.fail(nothingLeft)] }
        let number = replacement ?? facts.next
        return source + [.save(.rebuilt, as: number, .replacement(of: current.number)), .install(.version(number))]
    }

    // MARK: From before versions

    /// Puts the checkpoint's source back and saves it with the build it belongs to.
    private static func adopt(_ old: StepOneJournal, _ facts: BootFacts) -> [BootStep] {
        guard old.phase != .done else { return settle(facts) + [.clearJournal] }
        let end = offer(old.prompt) + [.clearJournal]
        let isSwapping = old.phase == .swapping
        // Its swap kept the old build in `Previous/` before it wrote the journal, so that is the one to go back to.
        let app = isSwapping ? facts.stepOnePrevious : facts.isPristineInstalled ? facts.pristine : nil
        if let current = facts.current, app == nil || app?.hash == current.app?.hash {
            // Already saved, by a recovery that was cut short.
            return bringBack(current, facts, isSourceIts: false, isInstalled: !isSwapping && facts.isInstalled(current)) + end
        }
        let source: BootStep = facts.isCheckpointLost ? .tell(.sourceMayBeUnfinished) : .restoreCheckpoint(old.checkpointID)
        return [source] + save(app == nil ? .rebuilt : isSwapping ? .stepOnePrevious : .pristine, facts) + end
    }
}

private extension EditJournal {
    /// Its version is already the current one, which is how a change ends. For other data it was so all along.
    func isFinished(_ facts: BootFacts) -> Bool { facts.current?.number == target && kind != .retryData }
}

private extension BootFacts {
    func isInstalled(_ version: Saved) -> Bool {
        // A record that can't be read says nothing, and `state.json` does.
        installed.map { version.app == nil || $0.build == version.app?.build } ?? false
    }

    /// An install writes its untouched copy first, so a death in between leaves the two apart.
    var isPristineInstalled: Bool {
        guard let pristine else { return false }
        return installed == nil || installed?.build == pristine.build
    }

    /// Whether the untouched copy is the same build as this version's lost one.
    func isPristine(of version: Saved, isInstalled: Bool) -> Bool {
        guard let pristine else { return false }
        return version.app.map { $0.hash == pristine.hash } ?? (isInstalled && isPristineInstalled)
    }
}

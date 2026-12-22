// SPDX-License-Identifier: Apache-2.0
import Foundation

/// Going back, trying other data, and opening what is installed when nothing saved is left. No guest may be running for
/// any of it, except where it says so.
extension CalculatorDisk {
    // MARK: Going back

    /// Puts the version the journal names in place of the current one, after a copy of the data as it is now. Call it once
    /// the guest has stopped. The version runs on the current data.
    func goBack() throws {
        guard case .inFlight(let change) = try journal.contents(), change.kind == .goBack else { throw EditJournalError.noJournal }
        if let container = try container() {
            let copy = try versions.replacedData.stageCopy(of: container, usedBy: change.previous, isFallback: true)
            try journal.write(change.keepingData(copy))
        }
        try versions.restoreSource(.version(change.target))
        try installation.install(versions.app(for: .version(change.target)))
    }

    // MARK: Other data

    /// Gives the version being gone back to its own data, once. False when it has had it, or there is none that differs. Also
    /// once it has drawn: it can open the data it has, and something may have been typed since.
    func giveVersionItsData() throws -> Bool {
        guard case .inFlight(let change) = try journal.contents(), change.kind == .goBack, change.replacedData == nil,
              !change.didDraw, change.keptData != nil, let container = try container(),
              let data = ownData(of: change.target).first(where: { !ContainerCopy.isCurrent($0, of: container) }) else { return false }
        try exchange(data, with: container, for: change)
        return true
    }

    /// Gives the current version the data from before a change that was undone, an edit or a go-back, when it won't start on
    /// what that change left. False when there is none, or it is the same.
    func giveCurrentItsData() throws -> Bool {
        guard case .none = try journal.contents(), let current = versions.current(installedBuild: nil),
              let container = try container(),
              let data = [dataBeforeFailure(of: current), versions.replacedData.fallback(for: current)].compactMap({ $0 })
                  .first(where: { !ContainerCopy.isCurrent($0, of: container) }) else { return false }
        // No version works with what is there now, so it isn't marked as any version's.
        let copy = try versions.replacedData.stageCopy(of: container, usedBy: nil)
        try exchange(data, with: container, for: EditJournal(kind: .retryData, phase: .swapping, target: current, prompt: "",
                                                             previous: current, keptData: copy))
        return true
    }

    /// The journal names both copies before anything moves, so undoing it needs only the one that was kept.
    private func exchange(_ data: URL, with container: URL, for change: EditJournal) throws {
        let stamp = try versions.replacedData.stage(data, for: container)
        try journal.write(change.replacingData(stamp))
        try versions.replacedData.exchange(stamp, with: container)
    }

    /// The copies a version is known to have worked with, newest first.
    private func ownData(of number: Int) -> [URL] {
        let kept = versions.replacedData.latest(usedBy: number).flatMap(versions.replacedData.data)
        return [dataBeforeFailure(of: number), kept, versions.data(for: .version(number))].compactMap { $0 }
    }

    /// The failed version holds it until the version it was made from has drawn.
    private func dataBeforeFailure(of number: Int) -> URL? {
        versions.readableRecord(for: .candidate)?.parent == number ? versions.data(for: .candidate) : nil
    }

    private func container() throws -> URL? {
        try installation.state().container.flatMap { DiskEntry.isFolder($0) ? $0 : nil }
    }

    // MARK: Opening what is installed

    /// Whether anything is installed to open.
    func hasInstalledApp() -> Bool { (try? installation.state().isInstalled) ?? false }

    /// Whether what is installed is what the last edit made, and not the version from before it.
    func isNewVersionInstalled() -> Bool { installedNewVersion() != nil }

    /// The record of what the last edit or reset made, if that is what is installed.
    func installedNewVersion() -> VersionRecord? {
        guard let next = try? versions.nextNumber(), case .unfinished(let place)? = versions.location(of: next),
              let record = versions.readableRecord(for: place), let build = record.buildNumber,
              build == (try? installation.state().build) else { return nil }
        return record
    }

    /// Saves what is installed as the newest version, with the source of the version of the same build if that is left,
    /// else the one on disk. Repeatable. Works while it runs.
    func keepInstalled() throws -> RecoveryNotice? {
        let state = try installation.state()
        guard state.isInstalled, let build = state.build else { throw VersionStoreError.unusableApp }
        let current = versions.current(installedBuild: nil)
        if let current, versions.record(for: .version(current))?.buildNumber == build {
            try journal.clear()   // saved already, by a call that was cut short
            return nil
        }
        guard state.pristine.flatMap({ versions.inspect($0) })?.buildNumber == build else {
            // The installed copy can't be saved, since signing has changed it.
            guard let same = versions.version(ofBuild: build) else { throw VersionStoreError.unusableApp }
            try versions.restoreSource(.version(same.number))
            try versions.setCurrent(same.number)
            try journal.clear()
            return nil
        }
        let made = installedNewVersion(), isRequest = made != nil && made?.isOriginal != true
        var notice: RecoveryNotice? = .sourceMayBeUnfinished
        if let place = versions.source(ofBuild: build), (try? versions.restoreSource(place)) != nil {
            notice = isRequest ? .changeKept : nil
        }
        try perform(.save(.pristine, as: versions.nextNumber(), .child(of: current)))
        try journal.clear()
        return notice
    }
}

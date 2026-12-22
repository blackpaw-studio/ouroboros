// SPDX-License-Identifier: Apache-2.0
import AgentKit
import Foundation

/// The calculator the app ships with, among the versions and as the project's source.
extension VersionStore {
    /// The whole version that is `seed`; nil when it has to be built. Only version 0 and those a reset built can be, since
    /// an edit that ended at the same text is still that edit. The current one if it is one of them, else the newest.
    public func original(matching seed: CalculatorSeed) -> Int? {
        lock.withLock {
            let current = currentUnlocked(installedBuild: nil)
            let matches = savedRecords()
                .filter { ($0.number == 0 || $0.record.isOriginal == true) && isSource(of: $0.number, seed) }
                .map(\.number).reversed()
            return (matches.filter { $0 == current } + matches.filter { $0 != current })
                .first { checkedRecord(.version($0)) != nil }   // last, because it reads the whole app
        }
    }

    private func isSource(of number: Int, _ seed: CalculatorSeed) -> Bool {
        let source = Self.sourceURL(in: entry(.version(number)))
        guard !seed.files.isEmpty, let data = try? io.read(source.appendingPathComponent(AgentSnapshotStore.orderFileName)),
              let names = AgentSnapshotStore.sourceNames(decoding: data),
              names.sorted() == seed.files.map(\.name).sorted() else { return false }
        return seed.files.allSatisfy { (try? io.read(source.appendingPathComponent($0.name))) == Data($0.contents.utf8) }
    }

    /// Makes `seed` the project's whole source, as in a fresh install: nothing else that was added to the project stays, and
    /// its settings are the defaults, with the SDK the current version is built with. Nothing in the project is touched until
    /// all of it has been written and checked. Repeatable.
    func putOriginalInPlace(_ seed: CalculatorSeed) throws {
        try lock.withLock {
            guard !seed.files.isEmpty else { throw CocoaError(.fileNoSuchFile) }
            try seed.files.forEach { try ProjectStore.validateFileName($0.name, existing: [], reserved: OuroborosAgentSetup.reservedFileNames) }   // before they become paths
            let build = currentUnlocked(installedBuild: nil).flatMap(buildSettings).map { BuildSettings.default.withSDKVersion($0.sdkVersion) }
            let parts = try AgentSnapshotStore.folderFiles(sources: seed.files.map { (name: $0.name, data: Data($0.contents.utf8)) },
                                                           build: build ?? .default, date: Date())
            let folder = VersionStoreIO.temporaryURL(in: root)
            defer { try? io.remove(folder) }   // `sweep` finds it otherwise
            try io.createDirectory(folder)
            try parts.forEach { try io.write($0.data, folder.appendingPathComponent($0.name)) }
            _ = try snapshots.restoreExactly(from: folder)
        }
    }

    private func buildSettings(of number: Int) -> BuildSettings? {
        let file = Self.sourceURL(in: entry(.version(number))).appendingPathComponent(AgentSnapshotStore.settingsFileName)
        return (try? io.read(file)).flatMap(AgentSnapshotStore.buildSettings(decoding:))
    }
}

// SPDX-License-Identifier: Apache-2.0
import Foundation

/// What is left of a version, for deciding how to bring it back.
struct VersionCondition {
    let record: VersionRecord?
    /// The stored app is the one the record names.
    let hasApp: Bool
    let hasSource: Bool
    var isUsable: Bool { hasApp && hasSource }
}

extension VersionStore {
    func condition(of place: VersionPlace) -> VersionCondition {
        lock.withLock {
            let entry = entry(place), record = plainRecord(place)
            return VersionCondition(record: record, hasApp: record != nil && inspect(appURL(in: entry))?.executableHash == record?.executableHash,
                                    hasSource: hasSource(entry))
        }
    }

    /// A whole copy of the source that `build` was made from: a saved version's, or that of one that failed. Its app may be
    /// damaged.
    func source(ofBuild build: Int) -> VersionPlace? {
        lock.withLock {
            ([.candidate] + ((try? numbers()) ?? []).reversed().map(VersionPlace.version))
                .first { plainRecord($0)?.buildNumber == build && hasSource(entry($0)) }
        }
    }
}

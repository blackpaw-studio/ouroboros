// SPDX-License-Identifier: Apache-2.0
import Foundation

/// What to do when the running version's process ends. Pure: the host feeds it each exit with the time and whether the
/// app was active, and acts on the verdict.
///
/// - The first crash of a version relaunches it. Only crashes of the same version add up: one of another version
///   starts that version's own count.
/// - A second crash within `window` goes back one version, and the count starts over: the version gone back to gets
///   the same rule.
/// - A second crash within `window` with nothing to go back to is the host screen, and the count starts over.
/// - An exit the version isn't to blame for (a compile was running beside it, or it left no crash report) never goes back.
///   It relaunches, and a second one within `window` is the host screen, so that this ends. Crashes are counted apart.
/// - An exit while the app is inactive (suspended and killed, or quit) is never blamed on the code: it relaunches and
///   counts as neither a crash nor part of a window.
public struct CrashRules: Sendable {
    public enum Verdict: Equatable, Sendable { case relaunch, goBack, hostScreen }

    public static let window: TimeInterval = 60

    private var lastCrash: (date: Date, version: Int)?
    private var lastOther: (date: Date, version: Int)?

    public init() {}

    public mutating func ended(at date: Date, wasActive: Bool, isToBlame: Bool = true, hasPrevious: Bool, version: Int) -> Verdict {
        guard wasActive else { return .relaunch }
        let last = isToBlame ? lastCrash : lastOther
        let isSecond = last.map { $0.version == version && date.timeIntervalSince($0.date) <= Self.window } ?? false
        let next = isSecond ? nil : (date: date, version: version)
        if isToBlame { lastCrash = next } else { lastOther = next }
        guard isSecond else { return .relaunch }
        return isToBlame && hasPrevious ? .goBack : .hostScreen
    }
}

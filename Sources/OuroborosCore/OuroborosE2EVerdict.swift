// SPDX-License-Identifier: Apache-2.0
import EditRunKit
import Foundation

/// What the `-ouroboros-e2e` scenario saw, written to `Documents/ouroboros-e2e/result.json`: every build the
/// scripted agent asked for, in order.
public struct OuroborosE2EObservations: Codable, Equatable, Sendable {
    public struct Edit: Codable, Equatable, Sendable {
        public enum Kind: String, Codable, Sendable {
            /// An edit that should reach the screen.
            case change
            /// An edit that doesn't compile: the agent must see the error and the screen must stay as it was.
            case broken
            /// The agent's fix for the broken edit before it.
            case fix
        }

        /// The build tool's answer (`AgentBuildResult`'s case).
        public enum Result: String, Codable, Sendable { case succeeded, failed, unavailable }

        public var kind: Kind
        public var result: Result
        /// An unavailable build's text (`"<step>: <message>"`).
        public var message: String?
        /// How many diagnostics a failed build handed the agent.
        public var diagnosticCount: Int
        /// The edit number on screen after the build; nil while the app's own root is.
        public var screenEdit: Int?
        /// The saved (`@AppStorage`) value read after the build.
        public var storedValue: Int
        /// Build start to swap, for an edit that reached the screen.
        public var totalMs: Double?
        /// The app's own state (`OuroborosE2EProbe`) read just before the build and after it settled on screen; nil
        /// when the app registers no probe. A swap must leave every value as it was.
        public var probeBefore: [String: String]?
        public var probeAfter: [String: String]?
        /// The app's peak memory footprint during the build.
        public var peakFootprintMB: Double?

        public init(kind: Kind, result: Result, message: String?, diagnosticCount: Int, screenEdit: Int?,
                    storedValue: Int, totalMs: Double?, probeBefore: [String: String]? = nil,
                    probeAfter: [String: String]? = nil, peakFootprintMB: Double? = nil) {
            self.kind = kind; self.result = result; self.message = message; self.diagnosticCount = diagnosticCount
            self.screenEdit = screenEdit; self.storedValue = storedValue; self.totalMs = totalMs
            self.probeBefore = probeBefore; self.probeAfter = probeAfter; self.peakFootprintMB = peakFootprintMB
        }
    }

    /// The saved value the scenario set before its first edit; no edit may change it.
    public var expectedStoredValue: Int
    public var edits: [Edit]

    public init(expectedStoredValue: Int, edits: [Edit]) {
        self.expectedStoredValue = expectedStoredValue; self.edits = edits
    }
}

public struct OuroborosE2EVerdict: Equatable, Sendable {
    public let failures: [String]
    public var passed: Bool { failures.isEmpty }

    /// The demo's script: (a) one change, (b) the fix after the broken edit, (c) ten more changes. An app's own script
    /// names its count (`OuroborosE2EScript.requiredEditsOnScreen`).
    public static let requiredEditsOnScreen = 12

    public static func judge(_ run: OuroborosE2EObservations,
                             requiredEditsOnScreen: Int = requiredEditsOnScreen) -> OuroborosE2EVerdict {
        var failures: [String] = []
        var screen: Int? = nil
        for (index, edit) in run.edits.enumerated() {
            let label = "Build \(index + 1) (\(edit.kind.rawValue))"
            if let message = edit.message.map(ReloadFailure.unmarked), message.hasPrefix("\(ReloadStep.load.rawValue):") {
                failures.append("\(label): loader error: \(message)")
            }
            if edit.storedValue != run.expectedStoredValue {
                failures.append("\(label): the saved value was \(edit.storedValue), not \(run.expectedStoredValue)")
            }
            failures += probeChanges(edit, label: label)
            switch edit.kind {
            case .change, .fix:
                failures += reachedScreen(edit, label: label, after: screen)
            case .broken:
                failures += stayedBroken(edit, label: label, screen: screen, next: run.edits.dropFirst(index + 1).first)
            }
            screen = edit.screenEdit
        }
        let fixedBreak = zip(run.edits, run.edits.dropFirst()).contains { broken, fix in
            broken.kind == .broken && broken.result == .failed && fix.kind == .fix && fix.result == .succeeded
        }
        if !fixedBreak { failures.append("No broken edit was seen failing and then fixed") }
        let onScreen = run.edits.filter { $0.kind != .broken && $0.result == .succeeded }.count
        if onScreen < requiredEditsOnScreen {
            failures.append("\(onScreen) edits reached the screen; \(requiredEditsOnScreen) are needed")
        }
        return OuroborosE2EVerdict(failures: failures)
    }

    /// Every probed value the app had before the build, unchanged after it.
    private static func probeChanges(_ edit: OuroborosE2EObservations.Edit, label: String) -> [String] {
        guard let before = edit.probeBefore else { return [] }
        let after = edit.probeAfter ?? [:]
        return before.keys.sorted().compactMap { key in
            let now = after[key]
            return now == before[key] ? nil : "\(label): \(key) was \(before[key] ?? "") before the build and \(now ?? "gone") after it"
        }
    }

    private static func reachedScreen(_ edit: OuroborosE2EObservations.Edit, label: String, after screen: Int?) -> [String] {
        guard edit.result == .succeeded else {
            return ["\(label): the build \(edit.result.rawValue)\(edit.message.map { ": \($0)" } ?? "")"]
        }
        guard let now = edit.screenEdit, now > screen ?? 0 else {
            return ["\(label): the screen shows edit \(edit.screenEdit.map(String.init) ?? "none"), not a newer one"]
        }
        return []
    }

    private static func stayedBroken(_ edit: OuroborosE2EObservations.Edit, label: String, screen: Int?,
                                     next: OuroborosE2EObservations.Edit?) -> [String] {
        var failures: [String] = []
        if edit.result != .failed || edit.diagnosticCount == 0 {
            failures.append("\(label): the agent saw no compiler error (\(edit.result.rawValue))")
        }
        if edit.screenEdit != screen {
            failures.append("\(label): the screen changed during a failed edit")
        }
        if next?.kind != .fix {
            failures.append("\(label): no fix followed it")
        }
        return failures
    }
}

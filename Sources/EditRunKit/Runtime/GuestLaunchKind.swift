// SPDX-License-Identifier: Apache-2.0
import Foundation

/// What a guest launch is for. The launcher runs one guest at a time for all three, but only the user's app owns the
/// editor's run state: a preview refresh must not stamp the project as launched, make Run turn into Stop, replace the
/// crash notice, or serve notifications.
public enum GuestLaunchKind: Equatable, Sendable {
    case app, tests, preview

    /// The kind of guest a build of `mode` produces.
    public init(_ mode: BuildMode) {
        switch mode {
        case .app: self = .app
        case .tests: self = .tests
        // A warm-up never packages, so it never launches; if one did, it must not count as the user's app.
        case .preview, .warmUp: self = .preview
        }
    }

    /// Whether reaching the first scene stamps the project's last launch (the Apps home screen orders its tiles by it).
    /// A tests guest resolves on exit, never on a first scene, so it has never stamped.
    public var stampsLastLaunch: Bool { self == .app }
    /// Whether the guest is the project's running app: Run shows Stop, the Apps tile says running, Show brings it back.
    /// A tests guest counts, as it always has.
    public var countsAsRunningApp: Bool { self != .preview }
    /// Whether the guest's notification requests are answered under the host's permission.
    public var servesNotifications: Bool { self != .preview }
    /// Whether its launch report, crash and exit are the editor's ("App stopped", Show log, the agent's checks).
    public var reportsToEditor: Bool { self != .preview }
}

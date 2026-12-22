// SPDX-License-Identifier: Apache-2.0
import Foundation

/// The installed calculator: what is there, and putting a stored build in its place. Closures, so a test can stop it.
public struct CalculatorInstallation: Sendable {
    public struct State: Equatable, Sendable {
        public var isInstalled: Bool
        public var build: Int?
        /// Its data. It outlives the app's own folder, which an interrupted install leaves missing.
        public var container: URL?
        /// The untouched copy of the last build that was installed.
        public var pristine: URL?
        /// The build from before the last swap, kept by the app before it kept versions.
        public var stepOnePrevious: URL?

        public init(isInstalled: Bool, build: Int? = nil, container: URL? = nil, pristine: URL? = nil, stepOnePrevious: URL? = nil) {
            self.isInstalled = isInstalled; self.build = build; self.container = container
            self.pristine = pristine; self.stepOnePrevious = stepOnePrevious
        }
    }

    public var state: @Sendable () throws -> State
    /// Installs a build over what is there and keeps the data. No guest may be running.
    public var install: @Sendable (URL) throws -> Void
    public var removeStepOnePrevious: @Sendable () throws -> Void

    public init(state: @escaping @Sendable () throws -> State, install: @escaping @Sendable (URL) throws -> Void,
                removeStepOnePrevious: @escaping @Sendable () throws -> Void) {
        self.state = state; self.install = install; self.removeStepOnePrevious = removeStepOnePrevious
    }

    public static func live(root: URL, bundleID: String) -> CalculatorInstallation {
        CalculatorInstallation(
            state: { try GuestInstaller(root: root).calculatorState(bundleId: bundleID) },
            install: { try GuestInstaller(root: root).install(app: $0, bundleId: bundleID) },
            removeStepOnePrevious: { try GuestInstaller(root: root).removePrevious(bundleId: bundleID) })
    }
}

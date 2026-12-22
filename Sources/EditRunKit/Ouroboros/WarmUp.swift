// SPDX-License-Identifier: Apache-2.0
import Foundation

/// The compiler's first run after an install takes about 21 s, so once the calculator is on screen the host compiles it
/// once more and throws the result away (`BuildMode.warmUp`). This is the rule for when.
public enum WarmUp {
    public struct State: Equatable, Sendable {
        /// The current version has drawn, so the person is already calculating.
        public var versionHasDrawn: Bool
        public var hasWarmedUpThisProcess: Bool
        /// Any build has finished in this process: the compiler is warm already.
        public var hasBuiltThisProcess: Bool
        public var editIsInFlight: Bool
        public var appIsActive: Bool

        public init(versionHasDrawn: Bool, hasWarmedUpThisProcess: Bool, hasBuiltThisProcess: Bool, editIsInFlight: Bool,
                    appIsActive: Bool) {
            self.versionHasDrawn = versionHasDrawn; self.hasWarmedUpThisProcess = hasWarmedUpThisProcess
            self.hasBuiltThisProcess = hasBuiltThisProcess; self.editIsInFlight = editIsInFlight; self.appIsActive = appIsActive
        }
    }

    /// The build number every warm-up uses. Nothing is packaged or recorded under it.
    public static let buildNumber = 0

    public static func shouldRun(_ state: State) -> Bool {
        state.versionHasDrawn && !state.hasWarmedUpThisProcess && !state.hasBuiltThisProcess && !state.editIsInFlight
            && state.appIsActive
    }
}

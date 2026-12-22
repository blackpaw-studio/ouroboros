// SPDX-License-Identifier: Apache-2.0
import Foundation

/// What `Ouroboros { … }` shows at launch.
public enum StartupPlan {
    public enum Decision: Equatable, Sendable {
        /// No edit has been confirmed on screen yet, or Revert cleared it: show the app's own compiled root.
        case bundled
        /// Load the last good library.
        case loadLibrary(LastGood)
        /// The last good library is gone (or won't load, e.g. its certificate expired): build the working copy again.
        case rebuild(LastGood)
    }

    public static func decide(lastGood: LastGood?, libraryExists: Bool) -> Decision {
        guard let lastGood else { return .bundled }
        return libraryExists ? .loadLibrary(lastGood) : .rebuild(lastGood)
    }
}

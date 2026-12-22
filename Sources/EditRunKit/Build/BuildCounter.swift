// SPDX-License-Identifier: Apache-2.0
import Foundation

/// A persisted, strictly increasing build number. The app and its previews count separately, so a preview refresh
/// never moves the app's "Built #N".
public struct BuildCounter: Sendable {
    public let key: String

    public static let app = BuildCounter(key: "guestBuildNumber")
    public static let preview = BuildCounter(key: "guestPreviewBuildNumber")

    public init(key: String) { self.key = key }

    /// The next number, saved before it is returned.
    public func next(in defaults: UserDefaults = .standard) -> Int {
        let next = defaults.integer(forKey: key) + 1
        defaults.set(next, forKey: key)
        return next
    }
}

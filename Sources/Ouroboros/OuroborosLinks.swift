// SPDX-License-Identifier: Apache-2.0
#if os(iOS)
import Foundation
import OuroborosCore

/// For an app that shows `Ouroboros { … }` inside a UIKit scene (a `UIHostingController` and a scene delegate), where
/// SwiftUI's `.onOpenURL` never fires: forward every URL the scene receives.
///
/// ```swift
/// func scene(_ scene: UIScene, openURLContexts contexts: Set<UIOpenURLContext>) {
///     for context in contexts where OuroborosLinks.handle(context.url) { return }
///     // …the app's own links
/// }
/// ```
///
/// It answers true for the certificate import callback (`<urlScheme>://certificate`) and false for any other URL, which
/// the app handles as before. A SwiftUI `App` needs nothing: the wrapper's own `.onOpenURL` still handles it there.
public enum OuroborosLinks {
    @MainActor static let registry = OpenURLRegistry()

    @MainActor @discardableResult
    public static func handle(_ url: URL) -> Bool { registry.handle(url) }
}
#endif

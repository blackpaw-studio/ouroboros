// SPDX-License-Identifier: Apache-2.0
import AgentKit
/// What came of asking for a preview build.
public enum PreviewBuildAttempt<Product: Sendable>: Sendable {
    case built(Product)
    /// `errors` are the compiler's, at their places in the user's source; empty when the build failed for another reason.
    case failed(summary: String, errors: [Diagnostic] = [])
    /// Another build has the compiler; nothing ran.
    case busy
}

/// Compiles one preview from the project as saved on disk.
@MainActor
public protocol PreviewBuilding<Product>: AnyObject {
    /// Whatever `PreviewLaunching` needs to launch the build.
    associatedtype Product: Sendable

    func build(_ target: PreviewSession.Target) async -> PreviewBuildAttempt<Product>
}

/// Runs built previews in the one guest.
@MainActor
public protocol PreviewLaunching<Product>: AnyObject {
    associatedtype Product: Sendable

    /// Launches `product` in place of whatever guest is running, and returns once its own guest has ended. The launch
    /// counts as running from the call itself, before the first suspension, so `stopGuest` can always end it.
    /// `onDrawn` is called when the first frame is on screen.
    func launch(_ product: Product, onDrawn: @escaping @MainActor () -> Void) async -> GuestSession.ExitReason

    /// Stops the running guest, if any: the app or a preview.
    func stopGuest()
}

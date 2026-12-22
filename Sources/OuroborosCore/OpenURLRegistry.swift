// SPDX-License-Identifier: Apache-2.0
import Foundation

/// Who is waiting for an incoming URL. An app that hosts its views in a UIKit scene (`UIHostingController` with a scene
/// delegate) never reaches SwiftUI's `.onOpenURL`, so it hands each URL to `handle` itself.
///
/// A URL that arrives before any handler has registered (a cold launch by a link, before the session has started) is
/// held and offered, once, to the first handler to register.
@MainActor
public final class OpenURLRegistry {
    public typealias Handler = @MainActor (URL) -> Bool

    /// Cancel it when the handler's owner goes away.
    public final class Registration {
        private let id: UUID
        private weak var registry: OpenURLRegistry?
        fileprivate init(id: UUID, registry: OpenURLRegistry) { self.id = id; self.registry = registry }

        @MainActor public func cancel() { registry?.remove(id) }
    }

    /// The most early URLs kept. A handful is plenty: one launch URL, perhaps a few from a burst.
    public static let maxHeldURLs = 8

    private var handlers: [(id: UUID, handler: Handler)] = []
    private var heldURLs: [URL] = []
    private var hasHadHandler = false

    public init() {}

    @discardableResult
    public func register(_ handler: @escaping Handler) -> Registration {
        let id = UUID()
        handlers.append((id, handler))
        let held = heldURLs
        heldURLs = []
        hasHadHandler = true
        held.forEach { _ = handler($0) }
        return Registration(id: id, registry: self)
    }

    /// Offers `url` to the newest handler first and stops at the first that claims it. False when nobody did; with no
    /// handler registered yet, the URL is also held for the first one.
    @discardableResult
    public func handle(_ url: URL) -> Bool {
        if !hasHadHandler {
            heldURLs = Array((heldURLs + [url]).suffix(Self.maxHeldURLs))
            return false
        }
        return handlers.reversed().contains { $0.handler(url) }
    }

    fileprivate func remove(_ id: UUID) { handlers.removeAll { $0.id == id } }
}

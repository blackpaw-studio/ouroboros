// SPDX-License-Identifier: Apache-2.0
/// Tells the open preview panes that a full-screen launch is coming (Run, tests, a run link, the Open App intent): each
/// pane closes, so nothing of a preview builds or launches over the app. Announce before the build that precedes the
/// launch, and again before the launch itself.
///
/// An agent's own launches take the guest but leave the panes open, for the refresh that ends its turn. `hasOpenPane`
/// tells the agent to leave the last word to that refresh instead of launching the app.
///
/// Owners are held weakly, so a pane that goes away needs no unregistering.
@MainActor
public final class AppTakeover {
    private struct Entry {
        weak var owner: AnyObject?
        let isOpen: @MainActor () -> Bool
        let notify: @MainActor () -> Void
    }

    private var entries: [Entry] = []

    public init() {}

    /// Whether any registered pane is open.
    public var hasOpenPane: Bool { entries.contains { $0.isOpen() } }

    /// Calls `handler` with `owner` on each of the user's launches, until `owner` is gone or unregistered.
    public func register<Owner: AnyObject>(_ owner: Owner, isOpen: @escaping @MainActor (Owner) -> Bool = { _ in false },
                                           _ handler: @escaping @MainActor (Owner) -> Void) {
        entries.append(Entry(owner: owner, isOpen: { [weak owner] in owner.map(isOpen) ?? false },
                             notify: { [weak owner] in if let owner { handler(owner) } }))
    }

    public func unregister(_ owner: AnyObject) {
        entries.removeAll { $0.owner === owner || $0.owner == nil }
    }

    public func announce(by initiator: LaunchInitiator) {
        entries.removeAll { $0.owner == nil }
        guard initiator == .user else { return }
        for entry in entries { entry.notify() }
    }
}

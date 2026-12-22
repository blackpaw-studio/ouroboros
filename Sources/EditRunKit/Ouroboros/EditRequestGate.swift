// SPDX-License-Identifier: Apache-2.0
import AgentKit
import Foundation

/// The blank key's request channel. The calculator (a guest, so untrusted) drops an empty file named `edit-request`
/// into its capture folder; each `scan` turns one into a single call to `openPrompt`.
///
/// A request can only open the prompt, never start an edit: `openPrompt` carries nothing, and the file is never read
/// (its size, name and contents are the guest's). Only a regular file of that exact name counts. The folder is reached
/// with `ConfinedFile`, so a link planted in place of the file or of any folder on the way is not followed. A link or
/// folder of that name is ignored and left alone.
///
/// A request found while the app can't take it (an edit, a swap or an open sheet) is dropped and removed, never
/// queued. After one is accepted, and after the sheet closes (`promptDidClose`), requests are dropped for `cooldown`, so
/// a guest that rewrites the file in a loop gets one prompt. A dropped request doesn't extend the window.
@MainActor
public final class EditRequestGate {
    public static let fileName = "edit-request"
    public static let cooldown: Duration = .seconds(2)

    private let root: URL
    private let folder: [String]
    private let isAvailable: @MainActor () -> Bool
    private let openPrompt: @MainActor () -> Void
    private let now: @MainActor () -> ContinuousClock.Instant
    private var quietUntil: ContinuousClock.Instant?

    /// - Parameters:
    ///   - root: the guest's container, trusted. `folder` is the capture folder below it, each step guest-owned.
    ///   - isAvailable: whether the prompt may open now (idle, no sheet up).
    public init(root: URL, folder: [String], isAvailable: @escaping @MainActor () -> Bool,
                openPrompt: @escaping @MainActor () -> Void, now: @escaping @MainActor () -> ContinuousClock.Instant = { .now }) {
        self.root = root
        self.folder = folder
        self.isAvailable = isAvailable
        self.openPrompt = openPrompt
        self.now = now
    }

    /// Starts the quiet window after the prompt sheet closes.
    public func promptDidClose() { quietUntil = now() + Self.cooldown }

    /// Handles a request waiting in the folder, if there is one. Cheap and idempotent: call it on every folder event.
    public func scan() {
        // By name, not by listing: the folder is the guest's, and a guest that floods it mustn't cost the main thread more.
        guard ConfinedFile.regularFileExists(under: root, path: folder + [Self.fileName]) else { return }
        guard ConfinedFile.removeRegular(under: root, path: folder + [Self.fileName]) else { return }
        let instant = now()
        guard isAvailable(), quietUntil.map({ instant >= $0 }) ?? true else { return }
        quietUntil = instant + Self.cooldown
        openPrompt()
    }
}

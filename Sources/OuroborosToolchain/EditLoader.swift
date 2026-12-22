// SPDX-License-Identifier: Apache-2.0
import EditRunKit
import Foundation
import OuroborosCore

/// An edit's entry point, found in a loaded library. The library is never closed: its views may still be on screen.
public struct LoadedRoot: @unchecked Sendable {   // a code address, never written through
    let entry: UnsafeMutableRawPointer

    /// The edit's root view, boxed (an `AnyView`), made from `input` (the `Ouroboros` wrapper's; a `.root` entry ignores
    /// it). Main thread only: the entry asserts it with `MainActor.assumeIsolated`.
    @MainActor
    public func makeRoot(input: Any) -> Any { ReloadHandshake.call(entry, input: input) }
}

/// Loads an edit's library into this process and finds its `self_editing_root` entry.
public enum EditLoader {
    /// A failure is `dlerror()`'s text, after a plain explanation when the certificate's team isn't the app's.
    public static func load(_ library: URL) -> Result<LoadedRoot, ReloadMessage> {
        DynamicLibrary.open(library.path, symbol: EntrySource.symbol)
            .map(LoadedRoot.init(entry:))
            .mapError { ReloadMessage(SigningMessages.loadFailure($0.text)) }
    }
}

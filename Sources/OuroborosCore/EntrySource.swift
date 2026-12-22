// SPDX-License-Identifier: Apache-2.0
import Foundation

/// What an edit's entry makes the app's root from.
public enum EditEntry: Equatable, Sendable {
    /// A top-level view type made with no arguments, like `ContentView()`.
    case root(String)
    /// A top-level function the app's edits declare, `func name(_ input: Any) -> some View`, called with the input the
    /// `Ouroboros` wrapper was given (the app's launch values).
    case factory(String)
}

/// The generated file every edit adds: a C entry point that makes the app's root view, so the host can find and call it
/// with `dlsym` and `ReloadHandshake.call` (an `Any` box in, an `AnyView` box out).
public enum EntrySource {
    // The entry symbol and the `selfEditingRoot` function keep their pre-rename names on purpose: working copies and saved libraries on installed apps already use them.
    public static let symbol = "self_editing_root"

    public enum Failure: Error, Equatable, LocalizedError {
        case unusableRoot(String)
        case unusableFactory(String)

        public var errorDescription: String? {
            switch self {
            case .unusableRoot(let name):
                "Ouroboros needs a root view with a plain top-level name, like ContentView. \(name) is generic, nested "
                    + "or local: wrap it in a top-level view."
            case .unusableFactory(let name):
                "Ouroboros's entry must name a top-level function, like selfEditingRoot. \(name) is not a plain name."
            }
        }
    }

    /// The root view's name as the edit's own sources declare it. Only a non-generic, top-level type can be named from
    /// the generated file.
    public static func rootName(of type: Any.Type) throws -> String {
        let name = String(describing: type)
        let qualified = String(reflecting: type)
        guard isIdentifier(name), qualified.split(separator: ".").count == 2, qualified.hasSuffix(".\(name)") else {
            throw Failure.unusableRoot(qualified)
        }
        return name
    }

    /// Makes the entry for `.root(name)`.
    public static func make(rootName: String) -> String { source(making: "\(rootName)()", passesInput: false) }

    /// The host calls the entry on the main thread, which `assumeIsolated` checks (views are main-actor types). The view
    /// is made and stored inside the closure: an `AnyView` isn't `Sendable`, so Swift 6 mode refuses returning it, and
    /// refuses capturing the pointers too ("sending risks data races") unless they are `nonisolated(unsafe)` locals.
    public static func make(_ entry: EditEntry) throws -> String {
        switch entry {
        case .root(let name):
            guard isIdentifier(name) else { throw Failure.unusableRoot(name) }
            return make(rootName: name)
        case .factory(let name):
            guard isIdentifier(name) else { throw Failure.unusableFactory(name) }
            return source(making: "\(name)(input.assumingMemoryBound(to: Any.self).pointee)", passesInput: true)
        }
    }

    private static func source(making view: String, passesInput: Bool) -> String {
        let input = passesInput ? "    nonisolated(unsafe) let input = input\n" : ""
        return """
        import SwiftUI

        @_cdecl("\(symbol)")
        public func __selfEditingRoot(_ input: UnsafeMutableRawPointer) -> UnsafeMutableRawPointer {
        \(input)    nonisolated(unsafe) let made = UnsafeMutablePointer<Any>.allocate(capacity: 1)
            MainActor.assumeIsolated { made.initialize(to: AnyView(\(view))) }
            return UnsafeMutableRawPointer(made)
        }

        """
    }

    private static func isIdentifier(_ name: String) -> Bool {
        guard let first = name.unicodeScalars.first, first == "_" || CharacterSet.letters.contains(first) else { return false }
        return name.unicodeScalars.allSatisfy { $0 == "_" || CharacterSet.alphanumerics.contains($0) }
    }
}

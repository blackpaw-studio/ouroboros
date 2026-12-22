// SPDX-License-Identifier: Apache-2.0
import Testing
@testable import OuroborosCore

/// The generated entry: a root view made with no arguments, or an app function given the wrapper's input.
struct EntrySourceTests {
    @Test func aRootEntryMakesTheNamedRootWithNoArguments() throws {
        let source = try EntrySource.make(.root("ContentView"))

        #expect(source.contains("@_cdecl(\"\(EntrySource.symbol)\")"))
        #expect(source.contains("AnyView(ContentView())"))
        #expect(source == EntrySource.make(rootName: "ContentView"))
    }

    /// The app's function gets the input the host boxed (`ReloadHandshake.call(_:input:)`), unboxed as `Any`.
    @Test func aFactoryEntryHandsTheBoxedInputToTheNamedFunction() throws {
        let source = try EntrySource.make(.factory("selfEditingRoot"))

        #expect(source.contains("@_cdecl(\"\(EntrySource.symbol)\")"))
        #expect(source.contains("AnyView(selfEditingRoot(input.assumingMemoryBound(to: Any.self).pointee))"))
    }

    /// Swift 6 mode refuses capturing the pointers in `MainActor.assumeIsolated` ("sending risks data races"), so
    /// both entries hold them in `nonisolated(unsafe)` locals; Swift 5 mode accepts the same text (checked against the
    /// 6.4.2 frontend in both modes when this changed: the package tests have no on-device compiler).
    @Test func bothEntriesHoldTheirPointersInNonisolatedUnsafeLocals() throws {
        let root = try EntrySource.make(.root("ContentView"))
        let factory = try EntrySource.make(.factory("selfEditingRoot"))

        #expect(root.contains("nonisolated(unsafe) let made"))
        #expect(factory.contains("nonisolated(unsafe) let made"))
        #expect(factory.contains("nonisolated(unsafe) let input = input"))
    }

    @Test func aFactoryNameThatIsNotAPlainIdentifierIsRefused() {
        for name in ["", "self Editing", "make()", "App.root", "1root"] {
            #expect(throws: EntrySource.Failure.self) { try EntrySource.make(.factory(name)) }
        }
    }
}

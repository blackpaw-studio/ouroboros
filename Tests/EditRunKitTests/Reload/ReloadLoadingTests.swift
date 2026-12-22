// SPDX-License-Identifier: Apache-2.0
import Foundation
import Testing
@testable import EditRunKit

/// The loader against the real dynamic linker, and the factory convention a library and the host share.
@Suite struct ReloadLoadingTests {
    @Test func aMissingLibraryGivesTheLoadersOwnMessage() {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("no-such-\(UUID().uuidString).dylib").path
        let result = DynamicLibrary.open(path, symbol: ReloadHandshake.symbol)
        guard case .failure(let message) = result else { Issue.record("a missing file loaded"); return }
        #expect(message.text.hasPrefix("dlopen(\(path)"))
    }

    @Test func aLibraryWithoutTheFactoryNamesTheMissingSymbol() {
        let result = DynamicLibrary.open("/usr/lib/libSystem.B.dylib", symbol: ReloadHandshake.symbol)
        guard case .failure(let message) = result else { Issue.record("found a factory in libSystem"); return }
        #expect(message.text.contains(ReloadHandshake.symbol))
    }

    @Test func aSymbolThatIsThereIsFound() {
        guard case .success = DynamicLibrary.open("/usr/lib/libSystem.B.dylib", symbol: "getpid") else {
            Issue.record("getpid not found"); return
        }
    }

    /// The library side of the convention: reads its input from the box, returns a new box.
    private static let libraryFactory: ReloadHandshake.Factory = { input in
        let count = input.assumingMemoryBound(to: Any.self).pointee as! Int
        let out = UnsafeMutablePointer<Any>.allocate(capacity: 1)
        out.initialize(to: "count is \(count)")
        return UnsafeMutableRawPointer(out)
    }

    @Test func theFactoryGetsTheHostsValueAndItsResultComesBack() {
        let entry = unsafeBitCast(Self.libraryFactory, to: UnsafeMutableRawPointer.self)
        #expect(ReloadHandshake.call(entry, input: 7) as? String == "count is 7")
    }
}

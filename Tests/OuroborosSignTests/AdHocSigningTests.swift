// SPDX-License-Identifier: Apache-2.0
import Foundation
import OuroborosSign
import Testing

/// Ad hoc signing against the system's own checker and loader.
@Suite struct AdHocSigningTests {
    @Test(arguments: [TestLibrary.unsigned, .linkerSigned, .large])
    func aLibrarySignedAdHocPassesCodesignAndLoads(_ kind: TestLibrary) async throws {
        try await withTemporaryFolder { folder in
            let library = try kind.copy(to: folder)

            #expect(OuroborosCodeSigner.adhocSign(atPath: library.path))

            try shell("/usr/bin/codesign", ["--verify", "--strict", library.path])
            #expect(try loadAndCall(library) == 42)
        }
    }

    @Test func signingAdHocAgainWorks() async throws {
        try await withTemporaryFolder { folder in
            let library = try TestLibrary.unsigned.copy(to: folder)

            for _ in 1...2 {
                #expect(OuroborosCodeSigner.adhocSign(atPath: library.path))
                try shell("/usr/bin/codesign", ["--verify", "--strict", library.path])
                #expect(try loadAndCall(library) == 42)
            }
        }
    }

    @Test func aMissingFileOrSomethingElseThanALibraryFails() async throws {
        try await withTemporaryFolder { folder in
            let text = folder.appendingPathComponent("notes.txt"), contents = Data("not a library, only some text".utf8)
            try contents.write(to: text)

            #expect(!OuroborosCodeSigner.adhocSign(atPath: folder.appendingPathComponent("missing.dylib").path))
            #expect(!OuroborosCodeSigner.adhocSign(atPath: text.path))
            #expect(try Data(contentsOf: text) == contents)
        }
    }
}

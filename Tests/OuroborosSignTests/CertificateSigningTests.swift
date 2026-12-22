// SPDX-License-Identifier: Apache-2.0
import Foundation
import OuroborosSign
import Security
import Testing

/// Signing with an imported certificate. The signature is only read: macOS doesn't load a library whose team ID comes from a
/// certificate Apple didn't issue.
@Suite struct CertificateSigningTests {
    private static let bundleID = "studio.example.editor"

    @Test(arguments: TestCertificates.Format.allCases)
    func everyP12FormatSignsWithTheAppsIdentifierAndTeam(_ format: TestCertificates.Format) async throws {
        let p12 = try TestCertificates.shared().p12(format)
        try await withTemporaryFolder { folder in
            let library = try TestLibrary.linkerSigned.copy(to: folder)

            #expect(await sign([library], p12: p12, password: format.password) == nil)

            let signature = try SignatureBlobs(of: library)
            #expect(signature.codeDirectories.map(\.identifier) == [Self.bundleID, Self.bundleID])
            #expect(signature.codeDirectories.map(\.teamID) == [TestCertificates.teamID, TestCertificates.teamID])
            #expect(signature.certificateSignature?.authorities == ["Test Development", "Ouroboros Test Root"])
            #expect(signature.isIntact)
            let system = try CodeSignature(of: library)
            #expect(system.authorities == ["Test Development", "Ouroboros Test Root"])
            #expect(system.isIntact, "\(system.status)")
        }
    }

    @Test func aLibraryTooLargeForItsSignatureSpaceSignsAndSignsAgain() async throws {
        let p12 = try TestCertificates.shared().p12(.modern)
        try await withTemporaryFolder { folder in
            let library = try TestLibrary.large.copy(to: folder)

            for _ in 1...2 {
                #expect(await sign([library], p12: p12) == nil)
                #expect(try SignatureBlobs(of: library).isIntact)
            }
            #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["lib.dylib"], "nothing is left behind")
        }
    }

    @Test func everyPathIsSigned() async throws {
        let p12 = try TestCertificates.shared().p12(.modern)
        try await withTemporaryFolder { folder in
            let libraries = try ["a.dylib", "b.dylib"].map { try TestLibrary.unsigned.copy(to: folder, named: $0) }

            #expect(await sign(libraries, p12: p12) == nil)

            #expect(try libraries.map { try CodeSignature(of: $0).teamID } == [TestCertificates.teamID, TestCertificates.teamID])
        }
    }

    /// The shape of a library that iPhones are known to load into an app: entitlements belong to the app's own executable, and
    /// there is a code directory of each hash type.
    @Test(arguments: [TestLibrary.device, .large])
    func aLibraryForAnIPhoneHasNoEntitlementsAndBothHashTypes(_ kind: TestLibrary) async throws {
        let p12 = try TestCertificates.shared().p12(.modern)
        try await withTemporaryFolder { folder in
            let library = try kind.copy(to: folder)

            #expect(await sign([library], p12: p12) == nil)

            let signature = try SignatureBlobs(of: library)
            #expect(signature.blobs[SignatureBlobs.Slot.entitlements] == nil)
            #expect(signature.blobs[SignatureBlobs.Slot.derEntitlements] == nil)
            #expect(signature.codeDirectories.map(\.hashType) == [.sha1, .sha256])
            #expect(signature.codeDirectories.allSatisfy { $0.specialHashes[SignatureBlobs.Slot.entitlements] == nil })
            let hashes = try #require(signature.certificateSignature?.directoryHashes)
            #expect(hashes.short == signature.directoryHashes.short)
            #expect(hashes.full == signature.directoryHashes.full)
            #expect(signature.isIntact)
            let system = try CodeSignature(of: library)
            #expect(system.isIntact, "\(system.status)")
        }
    }

    // MARK: Failures

    enum BadCertificate: CaseIterable {
        case wrongPassword, garbage, empty, withoutTeam, withoutIssuer

        func p12() throws -> Data {
            let certificates = try TestCertificates.shared()
            return switch self {
            case .wrongPassword: certificates.p12(.modern)
            case .garbage: Data((0..<512).map { UInt8(truncatingIfNeeded: $0 &* 31) })
            case .empty: Data()
            case .withoutTeam: certificates.withoutTeam
            case .withoutIssuer: certificates.withoutIssuer
            }
        }

        var password: String { self == .wrongPassword ? "not the password" : TestCertificates.password }

        /// What the error has to name for someone to fix it.
        var reason: String {
            switch self {
            case .wrongPassword: "password"
            case .garbage, .empty: "p12"
            case .withoutTeam: "team ID"
            case .withoutIssuer: "issuer"
            }
        }
    }

    @Test(arguments: BadCertificate.allCases)
    func aBadCertificateFailsOnceAndLeavesTheLibraryAlone(_ certificate: BadCertificate) async throws {
        try await withTemporaryFolder { folder in
            let library = try TestLibrary.linkerSigned.copy(to: folder), before = try Data(contentsOf: library)

            let error = try await sign([library], p12: certificate.p12(), password: certificate.password)

            #expect(error?.contains(certificate.reason) == true, "\(error ?? "no error")")
            #expect(try Data(contentsOf: library) == before)
        }
    }

    @Test func aMissingFileFailsOnceAndIsNotCreated() async throws {
        let p12 = try TestCertificates.shared().p12(.modern)
        try await withTemporaryFolder { folder in
            let missing = folder.appendingPathComponent("missing.dylib")

            let error = await sign([missing], p12: p12)
            let files = try FileManager.default.contentsOfDirectory(atPath: folder.path)

            #expect(error?.contains("missing.dylib") == true)
            #expect(files.isEmpty)
        }
    }

    // MARK: Team ID

    @Test(arguments: TestCertificates.Format.allCases)
    func theTeamIDIsTheCertificatesOrganizationalUnit(_ format: TestCertificates.Format) throws {
        let p12 = try TestCertificates.shared().p12(format)
        #expect(OuroborosCodeSigner.teamId(forCertificate: p12, password: format.password) == TestCertificates.teamID)
    }

    @Test(arguments: [BadCertificate.wrongPassword, .garbage, .empty, .withoutTeam])
    func aCertificateThatCantBeReadHasNoTeamID(_ certificate: BadCertificate) throws {
        let p12 = try certificate.p12()
        #expect(OuroborosCodeSigner.teamId(forCertificate: p12, password: certificate.password) == nil)
    }

    // MARK: Secrets

    /// In a process of its own, because the signer prints from C++ straight to the file descriptors.
    @Test func thePasswordIsNeverPrinted() async throws {
        let certificates = try TestCertificates.shared()
        let result = try await #require(processExitsWith: .success,
                                        observing: [\.standardOutputContent, \.standardErrorContent]) {
            [p12 = certificates.p12(.modern) as Data, withoutTeam = certificates.withoutTeam as Data] in
            try await withTemporaryFolder { folder in
                let library = try TestLibrary.unsigned.copy(to: folder), text = folder.appendingPathComponent("notes.txt")
                try Data("not a library".utf8).write(to: text)
                let password = TestCertificates.password
                #expect(await sign([library], p12: p12, password: password) == nil)
                #expect(await sign([text], p12: p12, password: password) != nil)
                #expect(await sign([library], p12: withoutTeam, password: password) != nil)
                #expect(await sign([library], p12: p12, password: password + "-wrong") != nil)
                #expect(OuroborosCodeSigner.teamId(forCertificate: p12, password: password) != nil)
            }
            print("finished")
        }
        let output = String(decoding: result.standardOutputContent, as: UTF8.self)
        let errors = String(decoding: result.standardErrorContent, as: UTF8.self)
        #expect(output.contains("finished"), "the output was captured")
        #expect(!output.contains(TestCertificates.password))
        #expect(!errors.contains(TestCertificates.password))
    }
}

extension TestCertificates.Format {
    var password: String { self == .plain ? "" : TestCertificates.password }
}

/// Signs and returns the error, or nil. A second callback for the same call crashes the continuation.
private func sign(_ files: [URL], p12: Data, password: String = TestCertificates.password) async -> String? {
    await withCheckedContinuation { continuation in
        OuroborosCodeSigner.signPaths(files.map(\.path), bundleId: "studio.example.editor", certificate: p12,
                                      password: password) { success, error in
            continuation.resume(returning: success ? nil : error ?? "")
        }
    }
}

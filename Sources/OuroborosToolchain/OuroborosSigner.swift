// SPDX-License-Identifier: Apache-2.0
import EditRunKit
import Foundation
import OuroborosCore
import OuroborosSign

/// Signs an edit's library before it is loaded into the app: ad hoc on the simulator, with the imported certificate
/// on a phone (the library must be signed by the app's own team). ZSign is linked into the app, so nothing is dlopened.
public struct OuroborosSigner: Sendable {
    public static let noCertificateMessage = "No signing certificate. Import one from SideStore first."

    private let certificate: @Sendable () throws -> ImportedCertificate?
    private let bundleID: String

    /// `certificate` reads the Keychain on each sign, so an import takes effect at the next edit. It returns nil when
    /// there is no certificate and throws when the Keychain can't be read.
    public init(certificate: @escaping @Sendable () throws -> ImportedCertificate?, bundleID: String = Bundle.main.bundleIdentifier ?? "") {
        self.certificate = certificate
        self.bundleID = bundleID
    }

    public func sign(_ library: URL) async -> Result<Void, ReloadMessage> {
        #if targetEnvironment(simulator)
        return OuroborosCodeSigner.adhocSign(atPath: library.path) ? .success(()) : .failure(ReloadMessage("ZSign couldn't sign it ad hoc."))
        #else
        let certificate: ImportedCertificate
        do {
            guard let stored = try self.certificate() else { return .failure(ReloadMessage(Self.noCertificateMessage)) }
            certificate = stored
        } catch {
            return .failure(ReloadMessage(Self.keychainMessage(error)))
        }
        let bundleID = bundleID
        return await withCheckedContinuation { continuation in
            // ZSign calls back exactly once, from its own queue.
            OuroborosCodeSigner.signPaths([library.path], bundleId: bundleID, certificate: certificate.p12,
                               password: certificate.password) { success, error in
                continuation.resume(returning: success ? .success(())
                                    : .failure(ReloadMessage(error ?? "ZSign failed without a reason.")))
            }
        }
        #endif
    }

    /// Why the certificate couldn't be read, in words: a locked phone asks to be unlocked.
    static func keychainMessage(_ error: any Error) -> String {
        SigningMessages.keychainFailure(status: (error as? SecItemKeychainItems.KeychainError)?.status,
                                        description: error.localizedDescription)
    }

    /// What the signer makes of a p12, for `SigningCertificateValidator`: the same reader signing uses.
    public static func read(_ certificate: ImportedCertificate) -> SignerRead {
        if let teamID = OuroborosCodeSigner.teamId(forCertificate: certificate.p12, password: certificate.password) {
            return .teamId(teamID)
        }
        var items: CFArray?
        let status = SecPKCS12Import(certificate.p12 as CFData,
                                     [kSecImportExportPassphrase as String: certificate.password] as CFDictionary, &items)
        return status == errSecAuthFailed ? .wrongPassword : .unreadable
    }
}

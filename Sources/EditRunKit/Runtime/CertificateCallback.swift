// SPDX-License-Identifier: Apache-2.0

import Foundation

/// A signing certificate and its password. Its descriptions never show either.
public struct ImportedCertificate: Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public let p12: Data
    public let password: String

    public init(p12: Data, password: String) {
        self.p12 = p12
        self.password = password
    }

    public var description: String { "ImportedCertificate(redacted)" }
    public var debugDescription: String { description }
}

/// Why a certificate callback was refused. The messages are for people; none quotes the callback.
public enum CertificateCallbackError: Error, Equatable, Sendable, LocalizedError {
    case wrongScheme, wrongHost, missingCertificate, missingPassword, invalidBase64, emptyCertificate

    public var errorDescription: String? {
        switch self {
        case .wrongScheme: "That link is for a different app."
        case .wrongHost: "That link isn't a certificate import."
        case .missingCertificate: "The store didn't send a certificate. Try again, or import a .p12 file instead."
        case .missingPassword: "The store didn't send the certificate's password. Try again, or import a .p12 file instead."
        case .invalidBase64: "The certificate from the store is damaged. Try again, or import a .p12 file instead."
        case .emptyCertificate: "The store sent an empty certificate. Try again, or import a .p12 file instead."
        }
    }
}

/// The certificate export of SideStore and AltStore: the URL that asks for it, and the one that brings it back.
///
/// The request carries a template of the app's own URL. Once the user agrees, the store replaces the template's two
/// placeholders with the certificate, as base64, and its password, and opens the result.
public enum CertificateCallback {
    public static let defaultScheme = "ouroboros"

    private static let host = "certificate"
    private static let certificateKey = "cert"
    private static let passwordKey = "password"

    public static func importURL(for store: SigningStore = .sideStore, callbackScheme: String = defaultScheme) -> URL {
        let template = "\(callbackScheme)://\(host)?\(certificateKey)=$(BASE64_CERT)&\(passwordKey)=$(PASSWORD)"
        // Everything but letters and digits is escaped, so the template's own "&" and "=" don't end the parameter.
        guard let value = template.addingPercentEncoding(withAllowedCharacters: .alphanumerics),
              let url = URL(string: "\(store.certificateScheme)://\(host)?callback_template=\(value)")
        else { preconditionFailure("an escaped template always makes a URL") }
        return url
    }

    public static func parse(_ url: URL, callbackScheme: String = defaultScheme) -> Result<ImportedCertificate, CertificateCallbackError> {
        guard url.scheme?.lowercased() == callbackScheme.lowercased() else { return .failure(.wrongScheme) }
        guard url.host?.lowercased() == host else { return .failure(.wrongHost) }

        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        guard let base64 = items.first(where: { $0.name == certificateKey })?.value else { return .failure(.missingCertificate) }
        guard let password = items.first(where: { $0.name == passwordKey })?.value else { return .failure(.missingPassword) }
        guard let p12 = decode(base64) else { return .failure(.invalidBase64) }
        guard !p12.isEmpty else { return .failure(.emptyCertificate) }
        return .success(ImportedCertificate(p12: p12, password: password))
    }

    /// `base64` has been unescaped once, as a query value. An escape that is still there means the value was escaped
    /// twice, which `URL(string:)` does to a callback with, say, a space in its password. Base64 has no "%", so undoing
    /// it is safe here; a password may have one, so it's left as it is.
    private static func decode(_ base64: String) -> Data? {
        base64.removingPercentEncoding.flatMap { Data(base64Encoded: $0) }
    }
}

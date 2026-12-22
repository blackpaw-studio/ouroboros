// SPDX-License-Identifier: Apache-2.0
import Foundation
import Security

/// Plain words for the certificate and loader failures a person can act on.
public enum SigningMessages {
    public static let lockedKeychain = "Unlock your iPhone and try again: the signing certificate can't be read while it's locked."
    public static let otherTeam = "This certificate is from a different team than the app. Import the certificate from the "
        + "SideStore that installed this app."

    /// `<scheme>://certificate?…`, the store's answer to an import. Other links on the app's scheme are not, so they
    /// never use up an armed import.
    public static func isCertificateCallback(_ url: URL, scheme: String) -> Bool {
        url.scheme?.lowercased() == scheme.lowercased() && url.host?.lowercased() == "certificate"
    }

    /// A Keychain read that failed for a reason other than "no item": `status` is the Security framework's, when known.
    public static func keychainFailure(status: OSStatus?, description: String) -> String {
        status == errSecInteractionNotAllowed ? lockedKeychain : description
    }

    /// A failed `dlopen`, as `dlerror()` gave it. A Team ID mismatch gets the fix first, then the raw text.
    public static func loadFailure(_ raw: String) -> String {
        raw.localizedCaseInsensitiveContains("different Team IDs") ? "\(otherTeam)\n\n\(raw)" : raw
    }
}

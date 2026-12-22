// SPDX-License-Identifier: Apache-2.0

import Foundation

/// A way to import the signing certificate, as the UI lists them.
public enum CertificateImportOption: Hashable, Sendable {
    case store(SigningStore)
    case file
}

/// Finds the store that installed the app.
///
/// A store declares a type named after each app it installs, so that type settles it. Without one, a store that is on
/// the phone (one of its URL schemes can be opened) is the best guess. SideStore is asked about first, both times.
public struct StoreDetector {
    private let bundleId: String
    private let isTypeDeclared: (String) -> Bool
    private let canOpen: (String) -> Bool

    /// - Parameters:
    ///   - bundleId: The running app's, with the team suffix the store may have added.
    ///   - isTypeDeclared: Whether the system knows a type with this identifier.
    ///   - canOpen: Whether an installed app opens URLs with this scheme.
    public init(bundleId: String, isTypeDeclared: @escaping (String) -> Bool, canOpen: @escaping (String) -> Bool) {
        self.bundleId = bundleId
        self.isTypeDeclared = isTypeDeclared
        self.canOpen = canOpen
    }

    public func detect() -> SigningStore? {
        SigningStore.allCases.first { isTypeDeclared($0.installedTypePrefix + bundleId) }
            ?? SigningStore.allCases.first { $0.querySchemes.contains(where: canOpen) }
    }

    /// Every store, the detected one first, then the file.
    public static func importOptions(detected: SigningStore?) -> [CertificateImportOption] {
        let others = SigningStore.allCases.filter { $0 != detected }
        return ([detected].compactMap { $0 } + others).map(CertificateImportOption.store) + [.file]
    }
}

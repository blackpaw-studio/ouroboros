// SPDX-License-Identifier: Apache-2.0
#if os(iOS)   // the toolchain and UIKit are iOS only; macOS builds this target empty of them for `swift test`
import EditRunKit
import Foundation
import Observation
import os
import OuroborosCore
import UIKit
import UniformTypeIdentifiers

/// The app's signing certificate: kept in the Keychain, imported from SideStore or AltStore over the app's own URL
/// scheme (passed in by the app, which must declare it in `CFBundleURLTypes`), or from a .p12 file. A port of the
/// certificate half of Ouroboros's `RuntimeServices`.
@MainActor @Observable
public final class OuroborosCertificates {
    public let urlScheme: String
    /// The store that installed the app, detected once; nil when neither could be found.
    public let installingStore: SigningStore?
    public private(set) var hasCertificate = false
    public private(set) var teamID: String?
    /// The outcome of the last import, for the UI. Never contains certificate material.
    public private(set) var importMessage: String?
    public var isImporting: Bool { importer.isImporting }
    /// The import options in display order: the installing store first, the file import last.
    public var importOptions: [CertificateImportOption] { StoreDetector.importOptions(detected: installingStore) }

    @ObservationIgnored private let store: CertificateKeychain
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let importer: CertificateImportCoordinator
    @ObservationIgnored private var armedStore: SigningStore?
    // Kept as `selfEditing.certificateTeamID` on purpose: installed apps keep their certificate's team.
    private static let teamIDKey = "selfEditing.certificateTeamID"
    private static let log = Logger(subsystem: "Ouroboros", category: "certificate")

    public init(urlScheme: String, store: CertificateKeychain, defaults: UserDefaults = .standard,
                installingStore: SigningStore? = nil,
                read: @escaping @Sendable (ImportedCertificate) -> SignerRead = OuroborosSigner.read) {
        self.urlScheme = urlScheme.lowercased()
        self.store = store
        self.defaults = defaults
        self.installingStore = installingStore
        let validator = SigningCertificateValidator(read: read)
        importer = CertificateImportCoordinator(gate: CertificateImportGate(store: store, callbackScheme: urlScheme),
                                                validate: { validator.validate($0) })
        refresh()
    }

    /// The Keychain item is named after the app's bundle ID, so two Ouroboros apps never share one.
    public static func live(urlScheme: String, bundleID: String = Bundle.main.bundleIdentifier ?? "Ouroboros") -> OuroborosCertificates {
        OuroborosCertificates(urlScheme: urlScheme,
                                store: CertificateKeychain(items: SecItemKeychainItems(service: "\(bundleID).signing-certificate")),
                                installingStore: detectInstallingStore(bundleID: bundleID))
    }

    /// For the signer: read on each sign, so an import takes effect at the next edit. Nil means there is no
    /// certificate; a throw means the Keychain couldn't be read (a locked phone, say).
    public nonisolated var certificateSource: @Sendable () throws -> ImportedCertificate? {
        let store = store
        return { try store.load() }
    }

    /// Arms a single-use import (`CertificateImportGate`) and opens the store's certificate export.
    public func beginImport(_ signingStore: SigningStore = .sideStore) {
        importer.arm()
        armedStore = signingStore
        importMessage = nil
        UIApplication.shared.open(CertificateCallback.importURL(for: signingStore, callbackScheme: urlScheme)) { [weak self] opened in
            guard !opened else { return }
            Task { @MainActor in
                self?.importer.disarm()
                self?.importMessage = StoreCopy.openFailed(signingStore)
            }
        }
    }

    /// `<scheme>://certificate?…` from SideStore or AltStore; false for any other URL, which leaves an armed import
    /// waiting. Validation finishes later, off the main actor.
    @discardableResult
    public func handleOpenURL(_ url: URL) -> Bool {
        guard SigningMessages.isCertificateCallback(url, scheme: urlScheme) else { return false }
        Task { await process(url) }
        return true
    }

    /// Imports a p12 the user picked. Returns the failure to show, nil on success.
    public func importFile(_ data: Data, password: String) async -> String? {
        importMessage = nil
        return apply(await importer.importFile(data, password: password))
    }

    private func process(_ url: URL) async {
        let outcome = await importer.handle(url)
        if case .ignored(.expired) = outcome {
            importMessage = "The import took too long. \(StoreCopy.retryHint(.store(armedStore ?? .sideStore)))"
        }
        if let failure = apply(outcome) { importMessage = failure }
    }

    /// Logs the outcome (never material) and updates state. Returns the message for a rejected import.
    private func apply(_ outcome: CertificateImportOutcome) -> String? {
        var failure: String?
        switch outcome {
        case .ignored(.notPending):
            Self.log.notice("certificate callback ignored: no import pending")
        case .ignored(.expired):
            Self.log.notice("certificate callback ignored: pending import expired")
        case .rejected(let rejection):
            Self.log.notice("certificate import rejected at stage \(rejection.stage, privacy: .public)")
            failure = rejection.localizedDescription
        case .imported(let team):
            Self.log.notice("certificate imported (team \(team, privacy: .public))")
            defaults.set(team, forKey: Self.teamIDKey)
            importMessage = "Certificate imported (team \(team))."
        @unknown default:   // EditRunKit's enums aren't frozen when an app builds with library evolution
            Self.log.notice("certificate callback: unrecognised outcome")
        }
        refresh()
        return failure
    }

    private func refresh() {
        hasCertificate = (try? store.load()) != nil
        teamID = hasCertificate ? defaults.string(forKey: Self.teamIDKey) : nil
    }

    /// The app's Info.plist must list the stores' schemes (`SigningStore.querySchemes`) in `LSApplicationQueriesSchemes`;
    /// for one it doesn't list, `canOpenURL` says no.
    private static func detectInstallingStore(bundleID: String) -> SigningStore? {
        StoreDetector(bundleId: bundleID,
                      isTypeDeclared: { UTType($0)?.isDeclared ?? false },
                      canOpen: { scheme in URL(string: "\(scheme)://").map { UIApplication.shared.canOpenURL($0) } ?? false })
            .detect()
    }
}
#endif

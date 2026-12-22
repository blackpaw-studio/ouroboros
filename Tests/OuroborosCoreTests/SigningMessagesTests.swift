// SPDX-License-Identifier: Apache-2.0
import Foundation
import Security
import Testing
@testable import OuroborosCore

struct SigningMessagesTests {
    @Test func onlyTheCertificateHostOnTheAppsSchemeIsACertificateCallback() {
        #expect(SigningMessages.isCertificateCallback(URL(string: "demo://certificate?cert=a&password=b")!, scheme: "demo"))
        #expect(SigningMessages.isCertificateCallback(URL(string: "DEMO://Certificate?cert=a")!, scheme: "demo"))
        #expect(!SigningMessages.isCertificateCallback(URL(string: "demo://chat?open=1")!, scheme: "demo"))
        #expect(!SigningMessages.isCertificateCallback(URL(string: "demo:certificate")!, scheme: "demo"))
        #expect(!SigningMessages.isCertificateCallback(URL(string: "other://certificate?cert=a")!, scheme: "demo"))
    }

    @Test func aLockedKeychainAsksToUnlockInsteadOfSayingThereIsNoCertificate() {
        let message = SigningMessages.keychainFailure(status: errSecInteractionNotAllowed, description: "Keychain error: x")

        #expect(message.contains("Unlock"))
        #expect(!message.contains("No signing certificate"))
    }

    @Test func anyOtherKeychainFailureKeepsItsOwnText() {
        #expect(SigningMessages.keychainFailure(status: errSecDecode, description: "Keychain error: bad data")
            == "Keychain error: bad data")
        #expect(SigningMessages.keychainFailure(status: nil, description: "The stored signing certificate is unreadable.")
            == "The stored signing certificate is unreadable.")
    }

    @Test func aTeamIDMismatchExplainsWhichCertificateToImportAndKeepsTheRawError() {
        let raw = "dlopen(/x/Edit3.dylib, 0x0002): tried: '/x/Edit3.dylib' (code signature in <…> '/x/Edit3.dylib' not "
            + "valid for use in process: mapping process and mapped file (non-platform) have different Team IDs)"

        let message = SigningMessages.loadFailure(raw)

        #expect(message.hasPrefix("This certificate is from a different team than the app."))
        #expect(message.contains("SideStore that installed this app"))
        #expect(message.hasSuffix(raw))
    }

    @Test func anyOtherLoadFailureIsTheRawError() {
        #expect(SigningMessages.loadFailure("dlsym found no self_editing_root") == "dlsym found no self_editing_root")
    }
}

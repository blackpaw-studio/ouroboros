// SPDX-License-Identifier: Apache-2.0
#if os(iOS)   // the SwiftUI layer sits on the iOS-only toolchain glue
import Foundation
import OuroborosCore
import OuroborosToolchain

/// The GitHub token as one Keychain item (service `<bundle ID>.github`, account `token`): readable only while the
/// device is unlocked and never migrated off it (`SecItemKeychainItems`). Its own service, outside the agent keys'
/// `<bundle ID>.agent.*` items, so deleting one never touches the other.
struct KeychainGitHubToken: GitHubTokenStoring {
    private static let account = "token"
    let items: SecItemKeychainItems

    init(bundleID: String) { items = SecItemKeychainItems(service: "\(bundleID).github") }

    func readToken() throws -> String? { try items.read(account: Self.account).flatMap { String(data: $0, encoding: .utf8) } }
    func saveToken(_ token: String) throws { try items.write(account: Self.account, data: Data(token.utf8)) }
    func deleteToken() throws { try items.remove(account: Self.account) }
}
#endif

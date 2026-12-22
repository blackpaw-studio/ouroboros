// SPDX-License-Identifier: Apache-2.0
import Foundation

/// Where the GitHub token lives: the Keychain in the app (`KeychainGitHubToken`), memory in tests and demos.
public protocol GitHubTokenStoring: Sendable {
    func readToken() throws -> String?
    func saveToken(_ token: String) throws
    func deleteToken() throws
}

public enum GitHubToken {
    /// The fine-grained personal access token page, where the person makes one for the app's repo.
    public static let newTokenURL = URL(string: "https://github.com/settings/personal-access-tokens/new")!
    static let maxLength = 255

    /// A pasted token without the whitespace around it; nil when what's left can't be a token (empty, too long, or with
    /// spaces, control or non-ASCII characters).
    public static func cleaned(_ raw: String) -> String? {
        let token = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty, token.count <= maxLength,
              token.unicodeScalars.allSatisfy({ $0.isASCII && $0.value > 0x20 && $0.value < 0x7F }) else { return nil }
        return token
    }
}

/// A token held in memory only.
public final class InMemoryGitHubToken: GitHubTokenStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var token: String?

    public init(token: String? = nil) { self.token = token }

    public func readToken() throws -> String? { lock.withLock { token } }
    public func saveToken(_ token: String) throws { lock.withLock { self.token = token } }
    public func deleteToken() throws { lock.withLock { token = nil } }
}

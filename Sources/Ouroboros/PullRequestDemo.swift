// SPDX-License-Identifier: Apache-2.0
#if os(iOS) && (DEBUG || OUROBOROS_E2E)   // simulator screenshots; never in a shipped build
import Foundation
import OuroborosCore

/// `-ouroboros-pr-demo <row|confirm|token|result|error|outdated>`: the pull request UI on a sample offer, for
/// Scripts/sim-demo-pr-screens.sh. Its client can't reach the network: every request fails as offline.
enum PullRequestDemo {
    enum Scene: String {
        /// Settings with the Open pull request row.
        case row
        /// The confirm sheet, with a token saved.
        case confirm
        /// The confirm sheet asking for a token.
        case token
        /// The sheet after a pull request opened.
        case result
        /// The sheet after a conflict.
        case error
        /// Settings with edits an app update left without a baseline: no diff, no pull request.
        case outdated

        var hasToken: Bool { self != .row && self != .token }
        /// Settings alone, with no sheet over it.
        var isSettingsOnly: Bool { self == .row || self == .outdated }

        var phase: PullRequestModel.Phase? {
            switch self {
            case .result:
                .opened(.init(url: URL(string: "https://github.com/\(PullRequestDemo.manifest.repo)/pull/128")!, number: 128,
                              branch: "ouroboros/2026-12-20-make-the-list-badges-bigger-and-rounder"))
            case .error:
                .failed(.conflict(paths: ["App/List/ItemRow.swift"], branch: PullRequestDemo.manifest.baseBranch))
            case .row, .confirm, .token, .outdated:
                nil
            }
        }
    }

    static var scene: Scene? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "-ouroboros-pr-demo"), index + 1 < arguments.count else { return nil }
        return Scene(rawValue: arguments[index + 1])
    }

    static let manifest = OuroborosManifest(repo: "example/app", baseBranch: "develop",
                                            baseCommit: String(repeating: "0", count: 40), sourcesRoot: "App",
                                            paths: [:])

    static let offer = PullRequestOffer(
        repo: manifest.repo, baseBranch: manifest.baseBranch, baseCommit: manifest.baseCommit,
        changes: [.modified(path: "App/Detail/EmptyCard.swift", bundled: "", edited: "x"),
                  .modified(path: "App/Detail/SummaryCard.swift", bundled: "", edited: "x"),
                  .added(path: "App/Badge.swift", contents: "x"),
                  .modified(path: "App/List/ItemRow.swift", bundled: "", edited: "x")],
        prompts: ["Make the list badges bigger and rounder.", "Rename Last Updated on the summary card."])

    /// A session whose every request fails as offline.
    static let offlineSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [Offline.self]
        return URLSession(configuration: configuration)
    }()

    private final class Offline: URLProtocol {
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() { client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet)) }
        override func stopLoading() {}
    }
}
#endif

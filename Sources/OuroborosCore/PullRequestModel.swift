// SPDX-License-Identifier: Apache-2.0
import Foundation
import Observation

/// What a pull request would hold now: the changes from what the edits began from to the last good edit, for the
/// manifest's repo. There is none without a manifest, without a last good edit, when nothing differs, or when the edits
/// are outdated.
public struct PullRequestOffer: Equatable, Sendable {
    public let repo: String
    public let baseBranch: String
    /// The commit of the build the edits began on, which `changes` run from; not the current build's after an update.
    public let baseCommit: String
    public let changes: [FileChange]
    /// Why these edits can't be sent (`ChangeSet.Rejection`); the row still shows, and the sheet says why.
    public let rejection: String?
    /// The active chat's prompts, in order.
    public let prompts: [String]

    public init(repo: String, baseBranch: String, baseCommit: String, changes: [FileChange], rejection: String? = nil, prompts: [String]) {
        self.repo = repo; self.baseBranch = baseBranch; self.baseCommit = baseCommit; self.changes = changes; self.rejection = rejection
        self.prompts = prompts
    }

    public var suggestedTitle: String { PRText.title(firstPrompt: prompts.first) }

    /// `manifest`: this build's, for the repo and base branch. Files are mapped to repo paths by the baseline's.
    public static func make(manifest: OuroborosManifest?, edits: EditHistory.Edits, prompts: [String]) -> PullRequestOffer? {
        guard let manifest, case .since(let began, let edited) = edits, edited != began.files else { return nil }
        let baseCommit = began.manifest?.baseCommit ?? manifest.baseCommit
        func rejected(_ reason: String) -> PullRequestOffer {
            PullRequestOffer(repo: manifest.repo, baseBranch: manifest.baseBranch, baseCommit: baseCommit, changes: [],
                             rejection: reason, prompts: prompts)
        }
        guard let paths = began.manifest else { return rejected(EditHistory.outdatedMessage) }
        do {
            let changes = try ChangeSet.make(bundled: began.files, edited: edited, manifest: paths)
            guard !changes.isEmpty else { return nil }
            return PullRequestOffer(repo: manifest.repo, baseBranch: manifest.baseBranch, baseCommit: baseCommit,
                                    changes: changes, prompts: prompts)
        } catch {
            return rejected(error.errorDescription ?? "These edits can't be sent.")
        }
    }
}

/// The GitHub token and the one action the pull request sheet takes: open a pull request from an offer.
@MainActor @Observable
public final class PullRequestModel {
    public enum Phase: Equatable, Sendable {
        case ready
        case sending(PullRequestPublisher.Step)
        case opened(PullRequestPublisher.Opened)
        case failed(PublishError)
    }

    /// The app as the pull request body names it.
    public struct App: Sendable {
        public let name: String
        public let version: String
        public let build: String

        public init(name: String, version: String, build: String) { self.name = name; self.version = version; self.build = build }
    }

    public let manifest: OuroborosManifest
    public private(set) var phase: Phase = .ready
    public private(set) var hasToken: Bool
    /// The sheet's "Open as draft" choice: off until chosen, then remembered.
    public var opensAsDraft: Bool {
        didSet { defaults.set(opensAsDraft, forKey: Self.draftKey) }
    }
    // Under the `selfEditing` prefix like the app's other UserDefaults keys.
    private static let draftKey = "selfEditing.openAsDraft"
    /// Why the last pasted token wasn't saved.
    public private(set) var tokenError: String?

    @ObservationIgnored private let tokens: any GitHubTokenStoring
    @ObservationIgnored private let app: App
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let makeClient: @Sendable (String) -> GitHubClient
    @ObservationIgnored private let clock: @Sendable () -> Date
    @ObservationIgnored private let timeZone: TimeZone

    public init(manifest: OuroborosManifest, tokens: any GitHubTokenStoring, app: App,
                makeClient: @escaping @Sendable (String) -> GitHubClient, defaults: UserDefaults = .standard,
                clock: @escaping @Sendable () -> Date = { Date() }, timeZone: TimeZone = .current) {
        self.manifest = manifest; self.tokens = tokens; self.app = app; self.makeClient = makeClient
        self.clock = clock; self.timeZone = timeZone; self.defaults = defaults
        opensAsDraft = defaults.bool(forKey: Self.draftKey)
        hasToken = ((try? tokens.readToken()) ?? nil) != nil
    }

    public var isSending: Bool {
        if case .sending = phase { true } else { false }
    }

    // MARK: The token

    /// Saves a pasted token; false (with `tokenError`) when it can't be a token or the Keychain refuses it.
    @discardableResult
    public func saveToken(_ raw: String) -> Bool {
        guard let token = GitHubToken.cleaned(raw) else {
            tokenError = "That doesn't look like a GitHub token. Paste the whole token, with no spaces."
            return false
        }
        do {
            try tokens.saveToken(token)
            tokenError = nil
            hasToken = true
            if case .failed(let error) = phase, error.needsToken { phase = .ready }
            return true
        } catch {
            tokenError = "The token couldn't be saved: \(error.localizedDescription)"
            return false
        }
    }

    public func deleteToken() {
        do {
            try tokens.deleteToken()
            tokenError = nil
        } catch {
            tokenError = "The token couldn't be deleted: \(error.localizedDescription)"
        }
        hasToken = ((try? tokens.readToken()) ?? nil) != nil
    }

    // MARK: Opening

    /// Opens a pull request from `offer`, as a draft when `opensAsDraft`; a blank title takes the offer's. Ignored while one is being sent.
    public func open(_ offer: PullRequestOffer, title: String) async {
        guard !isSending else { return }
        if let rejection = offer.rejection { return phase = .failed(.invalidChanges(rejection)) }
        guard let token = (try? tokens.readToken()) ?? nil else {
            hasToken = false
            return phase = .failed(.unauthorized)
        }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let body: @Sendable ([FileChange]) -> String = { [app, baseCommit = offer.baseCommit, prompts = offer.prompts] written in
            PRText.body(.init(prompts: prompts, changes: written, appName: app.name, version: app.version, build: app.build,
                              baseCommit: baseCommit))
        }
        let draft = PullRequestPublisher.Draft(
            baseBranch: manifest.baseBranch, changes: offer.changes, title: trimmed.isEmpty ? offer.suggestedTitle : trimmed,
            body: body, branch: PRText.branchName(firstPrompt: offer.prompts.first, now: clock(), timeZone: timeZone),
            isDraft: opensAsDraft)
        phase = .sending(.readingBase)
        let publisher = PullRequestPublisher(client: makeClient(token))
        do {
            let opened = try await publisher.publish(draft) { step in
                Task { @MainActor [weak self] in self?.progressed(step) }
            }
            phase = .opened(opened)
        } catch {
            phase = .failed(error)
        }
    }

    /// Back to ready, unless a pull request is being sent.
    public func reset() {
        guard !isSending else { return }
        phase = .ready
    }

    private func progressed(_ step: PullRequestPublisher.Step) {
        if isSending { phase = .sending(step) }
    }

    #if DEBUG || OUROBOROS_E2E
    /// For the `-ouroboros-pr-demo` screenshots only.
    public func showForDemo(_ phase: Phase) { self.phase = phase }
    #endif
}

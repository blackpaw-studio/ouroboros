// SPDX-License-Identifier: Apache-2.0
import Foundation

/// Opens one pull request from a set of file changes, with sequential GitHub REST calls:
/// 1. the base branch's head and its tree; 2. each changed file as it is there, through `HunkApply`, before any write
/// (a conflict stops here and names the files); 3. a blob per written file, one tree on the base tree, one commit whose
/// parent is the base head; 4. a new branch, trying `-2` … `-20` when the name is taken (never moving a ref, never the
/// base branch); 5. the pull request, as a draft if asked. A retry starts over and makes a new branch.
public struct PullRequestPublisher: Sendable {
    public struct Draft: Sendable {
        public let baseBranch: String
        public let changes: [FileChange]
        public let title: String
        /// The body for the files the commit writes, known only once each was compared with the base branch.
        public let body: @Sendable (_ written: [FileChange]) -> String
        /// The branch name to try first (`PRText.branchName`).
        public let branch: String
        public let isDraft: Bool

        public init(baseBranch: String, changes: [FileChange], title: String,
                    body: @escaping @Sendable ([FileChange]) -> String, branch: String,
                    isDraft: Bool) {
            self.baseBranch = baseBranch; self.changes = changes; self.title = title; self.body = body; self.branch = branch
            self.isDraft = isDraft
        }
    }

    public struct Opened: Equatable, Sendable {
        public let url: URL
        public let number: Int
        public let branch: String

        public init(url: URL, number: Int, branch: String) { self.url = url; self.number = number; self.branch = branch }
    }

    public enum Step: Equatable, Sendable {
        case readingBase
        case comparing(Int, of: Int)
        case uploading(Int, of: Int)
        case committing
        case creatingBranch
        case openingPullRequest

        public var label: String {
            switch self {
            case .readingBase: "Reading the base branch…"
            case .comparing(let n, let total): "Comparing file \(n) of \(total)…"
            case .uploading(let n, let total): "Uploading file \(n) of \(total)…"
            case .committing: "Making the commit…"
            case .creatingBranch: "Creating the branch…"
            case .openingPullRequest: "Opening the pull request…"
            }
        }
    }

    let client: GitHubClient

    public init(client: GitHubClient) { self.client = client }

    public func publish(_ draft: Draft, progress: @Sendable (Step) -> Void = { _ in }) async throws(PublishError) -> Opened {
        let changes = draft.changes.sorted { $0.path < $1.path }
        guard !changes.isEmpty else { throw .nothingToSend }
        progress(.readingBase)
        let base = try await client.branchHead(draft.baseBranch)
        let baseTree = try await client.tree(ofCommit: base, branch: draft.baseBranch)

        var outcomes: [(change: FileChange, outcome: HunkApply.Outcome)] = []
        for (index, change) in changes.enumerated() {
            progress(.comparing(index + 1, of: changes.count))
            let outcome = switch try await client.file(change.path, at: base, branch: draft.baseBranch) {
            case .absent: HunkApply.apply(change, base: nil)
            case .text(let text): HunkApply.apply(change, base: text)
            case .unreadable: HunkApply.Outcome.conflict
            }
            outcomes.append((change, outcome))
        }
        let conflicts = outcomes.filter { $0.outcome == .conflict }.map(\.change.path)
        guard conflicts.isEmpty else { throw .conflict(paths: conflicts, branch: draft.baseBranch) }
        let writes = outcomes.filter { $0.outcome != .unchanged }
        guard !writes.isEmpty else { throw .nothingToSend }

        var entries: [TreeEntry] = []
        for (index, write) in writes.enumerated() {
            progress(.uploading(index + 1, of: writes.count))
            switch write.outcome {
            case .write(let text): entries.append(TreeEntry(path: write.change.path, sha: try await client.createBlob(text)))
            case .delete: entries.append(TreeEntry(path: write.change.path, sha: nil))
            case .unchanged, .conflict: break
            }
        }
        progress(.committing)
        let tree = try await client.createTree(base: baseTree, entries: entries)
        let commit = try await client.createCommit(message: "\(draft.title)\n\n\(PRText.signature)", tree: tree, parent: base)

        progress(.creatingBranch)
        let branch = try await createBranch(draft, at: commit)
        progress(.openingPullRequest)
        do {
            let pull = try await client.openPullRequest(title: draft.title, body: draft.body(writes.map(\.change)), head: branch, base: draft.baseBranch,
                                                        draft: draft.isDraft)
            return Opened(url: pull.url, number: pull.number, branch: branch)
        } catch {
            throw .pullRequestFailed(branch: branch, branchURL: GitHubClient.webURL(repo: client.repo, "tree", branch),
                                     reason: error.errorDescription ?? "GitHub refused it.")
        }
    }

    /// The first free name among the draft's candidates, never the base branch.
    private func createBranch(_ draft: Draft, at commit: String) async throws(PublishError) -> String {
        for candidate in PRText.branchCandidates(draft.branch) where candidate != draft.baseBranch {
            if try await client.createBranch(candidate, at: commit) { return candidate }
        }
        throw .branchesTaken
    }
}

// SPDX-License-Identifier: Apache-2.0
import Foundation

/// Why a pull request wasn't opened, in words the person can act on. None of them ever holds the token.
public enum PublishError: Error, Equatable, Sendable, LocalizedError {
    case noNetwork
    /// 401: the token is missing, revoked or expired. The UI asks for a new one.
    case unauthorized
    case rateLimited(reset: Date?)
    /// A 403 that isn't a rate limit.
    case forbidden(repo: String)
    case notFound(repo: String, branch: String)
    /// 409: an empty repository, or one GitHub is busy with.
    case busy
    /// 422 before the pull request: GitHub's own message.
    case rejected(String)
    /// 5xx.
    case unavailable
    /// The base branch changed these files where the edits touch them; nothing was written.
    case conflict(paths: [String], branch: String)
    case nothingToSend
    /// The edits can't go in a pull request (`ChangeSet.Rejection`).
    case invalidChanges(String)
    /// Every branch name up to `-20` exists.
    case branchesTaken
    /// An answer GitHub shouldn't give (a redirect, a malformed body, an unknown status).
    case unexpected(String)
    /// The branch was pushed but the pull request wasn't opened; the branch is there to open one by hand.
    case pullRequestFailed(branch: String, branchURL: URL, reason: String)

    /// Only a rejected token is fixed by entering another.
    public var needsToken: Bool { self == .unauthorized }

    public var errorDescription: String? {
        switch self {
        case .noNetwork: "No network. Check the connection and try again."
        case .unauthorized: "Token missing or expired. Enter a new GitHub token."
        case .rateLimited(let reset):
            "GitHub rate limit; try after \(reset.map { $0.formatted(date: .omitted, time: .shortened) } ?? "a few minutes")."
        case .forbidden(let repo):
            "Token can't write to \(repo). It needs Contents and Pull requests set to Read and write for that repository."
        case .notFound(let repo, let branch):
            "Can't see \(repo) or branch \(branch). Check that the token has access to the repository."
        case .busy: "Repository is empty or busy. Try again in a moment."
        case .rejected(let message): "GitHub refused it: \(message)"
        case .unavailable: "GitHub is unavailable. Try again later."
        case .conflict(let paths, let branch):
            "\(branch) changed \(paths.joined(separator: ", ")) where you edited \(paths.count == 1 ? "it" : "them"). "
                + "Nothing was sent."
        case .nothingToSend: "Nothing to send: \(PublishError.nothingToSendDetail)"
        case .invalidChanges(let message): message
        case .branchesTaken: "Every branch name for this pull request is taken. Delete old ouroboros/ branches and try again."
        case .unexpected(let message): "GitHub sent an unexpected answer (\(message))."
        case .pullRequestFailed(let branch, let link, let reason):
            "The branch \(branch) was pushed, but the pull request didn't open: \(reason) Open it from \(link.absoluteString)"
        }
    }

    static let nothingToSendDetail = "the base branch already has these edits."

    /// The error for an HTTP answer that isn't a success. `notFound` is what a 404 means at this step.
    static func from(status: Int, headers: [String: String], body: Data, repo: String, notFound: PublishError,
                     now: Date = Date()) -> PublishError {
        let message = GitHubMessage.decode(body)
        switch status {
        case 401: return .unauthorized
        case 403, 429:
            if headers["x-ratelimit-remaining"] == "0" {
                return .rateLimited(reset: headers["x-ratelimit-reset"].flatMap(TimeInterval.init).map(Date.init(timeIntervalSince1970:)))
            }
            if let wait = headers["retry-after"].flatMap(TimeInterval.init) { return .rateLimited(reset: now + wait) }
            if status == 429 || message.lowercased().contains("rate limit") { return .rateLimited(reset: nil) }
            return .forbidden(repo: repo)
        case 404: return notFound
        case 409: return .busy
        case 422: return .rejected(message.isEmpty ? "Validation failed" : message)
        case 500...599: return .unavailable
        default: return .unexpected("HTTP \(status)")
        }
    }

    /// A transport failure: the connectivity ones read as no network.
    static func from(_ error: URLError) -> PublishError {
        let offline: Set<URLError.Code> = [.notConnectedToInternet, .networkConnectionLost, .timedOut, .cannotFindHost,
                                           .cannotConnectToHost, .dnsLookupFailed, .internationalRoamingOff,
                                           .dataNotAllowed, .callIsActive]
        return offline.contains(error.code) ? .noNetwork : .unexpected("network error \(error.code.rawValue)")
    }
}

/// GitHub's error body: `message`, plus each `errors[].message` (or its `code` and `field`).
enum GitHubMessage {
    private struct Body: Decodable {
        struct Detail: Decodable { let message: String?; let code: String?; let field: String? }
        let message: String?
        let errors: [Detail]?
    }

    static func decode(_ data: Data) -> String {
        guard let body = try? JSONDecoder().decode(Body.self, from: data) else { return "" }
        let details = (body.errors ?? []).compactMap { $0.message ?? [$0.field, $0.code].compactMap { $0 }.joined(separator: " ") }
            .filter { !$0.isEmpty }
        return ([body.message].compactMap { $0 } + details).joined(separator: ": ")
    }
}

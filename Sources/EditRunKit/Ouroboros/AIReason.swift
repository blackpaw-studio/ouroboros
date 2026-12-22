// SPDX-License-Identifier: Apache-2.0
import AgentKit
import Foundation

/// Plain words for why the AI couldn't go on, and what to do about it when there is something. `AgentError` and the agent
/// write their reasons for a log, and an HTTP error is the provider's whole answer. The pill and the Log both show them
/// through this. `PlainReason` does the same for what goes wrong on the device.
public enum AIReason {
    /// True of any answer that isn't recognised: an error page, half a stream, a way of stopping the agent doesn't know.
    public static let unknown = "The AI didn't give an answer that could be used. Try again."

    private static let offline = "You're offline. Connect to the internet, then try again."
    private static let unreachable = "The AI couldn't be reached. Check your internet connection, then try again."
    private static let tooSlow = "The AI took too long to answer. Try again."
    private static let limit = "You've reached the AI provider's limit. Wait a few minutes, then try again."
    private static let busy = "The AI provider is having trouble right now. Try again in a few minutes."
    private static let rejectedKey = "Your AI key was rejected. Check it in Settings."
    private static let cutOff = "The AI's answer was cut off. Try asking for a smaller change."

    private static let offlineCodes = [URLError.notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff].map(\.rawValue)

    /// What the backends and the agent say without a body.
    private static let known: [String?: String] = [
        AgentError.rateLimited(retryAfter: nil).errorDescription: limit, AgentError.overloaded.errorDescription: busy,
        AgentError.unauthorized.errorDescription: rejectedKey, "output cut off": cutOff,
    ]

    public static func words(for reason: String) -> String {
        let reason = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        if let words = known[reason] { return words }
        if reason.hasPrefix("Network error:") { return words(forNetwork: reason) }
        guard let error = ProviderError(reason) else { return unknown }
        return error.kind.map(words(for:)) ?? error.readableMessage.map(redacted) ?? unknown
    }

    private static func words(forNetwork reason: String) -> String {
        guard let code = reason.firstMatch(of: #/URLError (-?\d+)/#).flatMap({ Int($0.1) }) else { return unreachable }
        if offlineCodes.contains(code) { return offline }
        return code == URLError.timedOut.rawValue ? tooSlow : unreachable
    }

    private static func words(for kind: ProviderError.Kind) -> String {
        switch kind {
        case .key: rejectedKey
        case .limit: limit
        case .server: busy
        }
    }
}

// MARK: The system log

extension AIReason {
    static let longestLogged = 1_000

    /// The reason as it was, for the system log, which other people may get to read. A server can send back anything, also the
    /// request it got, so of JSON only the error's kind and message are kept, and no key or header of anything.
    public static func forLog(_ reason: String) -> String {
        let text = if let error = ProviderError(reason) { error.summary }
            else if reason.trimmingCharacters(in: .whitespacesAndNewlines).first.map({ "{[".contains($0) }) == true { "JSON with no error in it that can be read (\(reason.utf8.count) bytes)" }
            else { reason }
        let safe = redacted(text)   // before the cut, which could leave half a key
        return safe.count > longestLogged ? safe.prefix(longestLogged) + "…" : safe
    }

    /// The backends take the key itself out already. This is for one that isn't exactly it: masked, cut, or somebody else's.
    private static func redacted(_ text: String) -> String {
        let header = #"(?i)((?:proxy-)?authorization|(?:set-)?cookie|[a-z_-]*api[ _-]?key|(?:x|anthropic|openai)-[a-z-]+)[\\"']*\s*[:=][^\r\n]*"#
        let token = #"(?i)\bbearer\s+\S+|\b(?:sk|pk|rk|gsk|xai|key)-[^\s"']+|\bAIza[\w-]+"#
        return text.replacingOccurrences(of: header, with: "$1: <redacted>", options: .regularExpression)
            .replacingOccurrences(of: token, with: "<redacted>", options: .regularExpression)
    }
}

/// The error in a provider's answer: `{"error": {"type", "code", "message"}}`, in which they all agree.
private struct ProviderError {
    enum Kind { case key, limit, server }

    private static let kinds: [String: Kind] = [
        "authentication_error": .key, "invalid_api_key": .key, "401": .key,
        "rate_limit_error": .limit, "rate_limit_exceeded": .limit, "429": .limit,
        "overloaded_error": .server, "api_error": .server, "server_error": .server, "timeout_error": .server, "internal_server_error": .server,
    ]

    private let labels: [String]
    private let message: String?

    init?(_ body: String) {
        guard let error = (try? JSONValue.parse(body))?["error"], case .object = error else { return nil }
        labels = [error["code"], error["type"]].compactMap { $0?.stringValue ?? $0?.intValue.map(String.init) }
        message = error["message"]?.stringValue
    }

    /// Nil when its message says it better.
    var kind: Kind? {
        labels.lazy.compactMap { Self.kinds[$0] ?? (Int($0).map { (500...599).contains($0) } == true ? .server : nil) }.first
    }

    /// Some providers pass on another one's answer as the message.
    var readableMessage: String? {
        guard let text = message?.trimmingCharacters(in: .whitespacesAndNewlines), let first = text.first, !"{[<".contains(first) else { return nil }
        return text
    }

    var summary: String { (labels + [message ?? "no message"]).joined(separator: ", ") }
}

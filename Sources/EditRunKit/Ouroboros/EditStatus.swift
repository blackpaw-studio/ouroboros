// SPDX-License-Identifier: Apache-2.0
import Foundation

/// What the host's controls say about an edit: a phase turned into a title, an optional detail and the buttons that
/// phase accepts. `nil` while idle.
///
/// Two rules hold for every phase. The old version is never said to be back until the restore has worked, and text that
/// belongs to the phase (a reply, an error) wins over `message`, so the agent's cheerful sign-off can't stand in for the
/// reason a later step failed.
public struct EditStatus: Equatable, Sendable {
    public enum Tone: Equatable, Sendable {
        case working
        /// Nothing is going on and nothing went wrong: the agent answered in words, or a new version waits for an answer.
        case notice
        case problem
    }

    public enum Action: Equatable, Sendable {
        case cancel, retry, dismiss
        /// Opens the question about the new version.
        case review
        /// Opens the AI's question.
        case answer
    }

    /// Details are cut here. The pill scrolls, but an API can return a whole web page as its error.
    public static let longestDetail = 1_000

    public let title: String
    public let detail: String?
    /// The whole text, for a reader that scrolls. `detail` is cut at `longestDetail`.
    public let fullDetail: String?
    public let tone: Tone
    public let actions: [Action]

    private init(_ title: String, _ detail: String? = nil, full: String? = nil, tone: Tone = .working, actions: [Action] = []) {
        self.title = title
        self.detail = detail
        self.fullDetail = full ?? detail
        self.tone = tone
        self.actions = actions
    }

    /// `title` replaces the phase's own when the message isn't about the edit in the session. Retry is offered then only if
    /// `canRetry` says so.
    public init?(phase: EditSession.Phase, message: String?, title: String? = nil, canRetry: Bool? = nil) {
        let canRetry = canRetry ?? (title == nil)
        if let title, case .failed = phase {
            self.init(title, Self.text(message), tone: canRetry ? .problem : .notice, actions: canRetry ? [.retry, .dismiss] : [.dismiss])
            return
        }
        switch phase {
        case .idle: return nil
        case .writing: self.init("Writing code…", actions: [.cancel])
        case .building: self.init("Building…", actions: [.cancel])
        case .fixing: self.init("Fixing…", actions: [.cancel])
        case .questioned: self.init("The AI has a question", tone: .notice, actions: [.answer, .cancel])
        case .cancelling: self.init("Cancelling…", "Any build in progress finishes first.")
        case .asking: self.init("Ready to open", Self.text(message), tone: .notice, actions: [.review])
        case .readyToSwap: self.init("Ready to switch", actions: [.cancel])
        case .swapping: self.init("Switching…")
        case .proving: self.init("Checking this version…")
        case .finishing(nil): self.init("Finishing…")
        case .finishing(let error?):
            self.init(title ?? "Couldn't finish the change", Self.text(PlainReason.words(for: error), message), tone: .problem, actions: [.retry])
        case .restoring(_, nil): self.init("Undoing the change…")
        case .restoring(_, let error?):
            // Not `message`: here it can only be the agent's reply from before the restore.
            self.init("Couldn't undo the change", Self.text(PlainReason.words(for: error)), tone: .problem, actions: [.retry])
        case .failed(let failure): self.init(failure: failure, message: message, canRetry: canRetry)
        }
    }

    private init(failure: EditSession.Failure, message: String?, canRetry: Bool) {
        let title: String, detail: String?
        var full: String?
        switch failure {
        case .answered(let reply):
            title = "No change made"
            detail = Self.text(reply, message).map(Self.withoutMarkdown) ?? "The AI finished without changing anything."
            full = Self.text(reply, message, cut: false).map(Self.withoutMarkdown)
        case .refused:
            title = "The AI said no"
            detail = Self.text(message) ?? "Nothing changed. Try asking another way."
        case .didNotBuild:
            title = "That change didn't build"
            detail = Self.text(message) ?? "Nothing changed. Try again, or ask for something simpler."
        case .apiError(let reason):
            title = "The AI had a problem"
            detail = Self.text(AIReason.words(for: reason))
        case .needsKey:
            title = "Check your AI key"
            detail = "It's missing or was rejected. Tap the ring to set it up, then retry."
        case .buildUnavailable(let reason):
            title = "Can't build right now"
            detail = Self.text(PlainReason.words(for: reason), message)
        case .interrupted:
            title = "The change was interrupted"
            // A recovery notice (a damaged checkpoint) replaces "nothing changed", which may not be true.
            detail = Self.text(message) ?? "Nothing changed. Keep the app open while it works."
        case .contextFull:
            title = "That was too much at once"
            detail = "Nothing changed. Try asking for a smaller change."
        case .couldNotStart(let reason):
            title = "Couldn't start the change"
            detail = Self.joined(Self.text(PlainReason.words(for: reason)), Self.text(message))
        case .couldNotSwap(let reason):
            // Given up before Open, nothing was tried to switch.
            title = reason == IsolationCheck.givenUp ? IsolationCopy.givenUpTitle : "Couldn't switch versions"
            detail = Self.joined(Self.text(PlainReason.words(for: reason)), Self.text(message))
        case .swapFailed:
            title = "That change didn't work"
            detail = Self.joined("The version you had is back.", Self.text(message))
        }
        let isAnswer = if case .answered = failure { true } else { false }
        self.init(title, detail, full: full, tone: isAnswer ? .notice : .problem, actions: canRetry ? [.retry, .dismiss] : [.dismiss])
    }

    /// What VoiceOver says when the phase moves, or `nil` if there is nothing new to say.
    public static func announcement(from old: EditSession.Phase, to new: EditSession.Phase, message: String?, title: String? = nil) -> String? {
        guard old != new else { return nil }
        guard let status = EditStatus(phase: new, message: message, title: title) else {
            switch old {
            case .finishing: return "Done. The new version is running."
            case .restoring: return "The change is undone."
            default: return nil
            }
        }
        return status.spoken
    }

    /// The same for a phase that stays while its words change, which is how a notice about the data can arrive.
    public static func announcement(ofNewWordsFrom old: EditStatus?, to new: EditStatus?) -> String? {
        old == new ? nil : new?.spoken
    }

    private var spoken: String { [title, detail].compactMap { $0 }.joined(separator: ". ") }

    // MARK: Text

    /// The first candidate with anything in it, trimmed and cut to length.
    private static func text(_ candidates: String?..., cut: Bool = true) -> String? {
        candidates.lazy
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
            .map { cut && $0.count > longestDetail ? $0.prefix(longestDetail) + "…" : $0 }
    }

    /// After a swap the message is about the data, which the reason says nothing of.
    private static func joined(_ parts: String?...) -> String? {
        let known = parts.compactMap { $0 }
        return known.isEmpty ? nil : known.joined(separator: " ")
    }

    /// Replies are written in Markdown. The pill shows plain text, and no links to tap by accident.
    private static func withoutMarkdown(_ text: String) -> String {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: text, options: options)).map { String($0.characters) } ?? text
    }
}

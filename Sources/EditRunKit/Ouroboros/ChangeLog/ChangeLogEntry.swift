// SPDX-License-Identifier: Apache-2.0
import Foundation

/// How an attempt ended. Only `kept` has an after picture; `failed`, `cancelled` and `interrupted` keep just the
/// picture taken before the change.
public enum ChangeLogOutcome: Codable, Equatable, Sendable {
    case running
    /// The new version went live as this version number.
    case kept(version: Int)
    case failed(reason: String)
    /// The agent replied without changing the app.
    case answered
    case cancelled(reason: String)
    /// The app died while the edit was open. `compile` names the compile that was running if the marker said so.
    case interrupted(compile: String?)

    public var isOpen: Bool { self == .running }

    /// Whether an after picture belongs with this outcome.
    var allowsAfterPicture: Bool {
        switch self {
        case .running, .kept: true
        case .answered, .failed, .cancelled, .interrupted: false
        }
    }
}

public enum ChangeLogPicture: String, Codable, CaseIterable, Sendable { case before, after }

/// One question the AI asked during an attempt. Like the prompt, it stays on the phone.
public struct ChangeLogQuestion: Codable, Equatable, Sendable {
    public let question: String
    /// Nil when it wasn't answered.
    public let answer: String?
    /// The person left the choice to the AI.
    public let youDecided: Bool
    public init(question: String, answer: String?, youDecided: Bool) {
        self.question = question; self.answer = answer; self.youDecided = youDecided
    }
}

/// One attempt. The prompt and pictures stay on the phone; nothing here is sent or printed to system logs.
public struct ChangeLogEntry: Codable, Equatable, Sendable, Identifiable {
    /// Sorts oldest to newest as a string.
    public let id: String
    public let prompt: String
    public let startedAt: Date
    public var endedAt: Date?
    public var outcome: ChangeLogOutcome
    /// The agent's closing sentence, cleaned by `ChangeLogSummary.clean`.
    public var summary: String?
    /// Its first version didn't work, so the agent had to repair it. Nil when it didn't, and in older entries.
    public var neededRepair: Bool?
    /// File names the person attached to the request. Nil when there were none, and in older entries.
    public var attachments: [String]?
    /// What the AI asked and what the person answered. Nil when it asked nothing, and in older entries.
    public var questions: [ChangeLogQuestion]?
    /// What it brought in from outside, kept or not. Nil in older entries, and when the app died in it.
    public var outside: OutsideContent?

    /// What to say about that beside the outcome.
    public static let repairNote = "Its first version didn't work, so it needed a repair."

    public init(id: String, prompt: String, startedAt: Date, endedAt: Date? = nil,
                outcome: ChangeLogOutcome = .running, summary: String? = nil, attachments: [String]? = nil) {
        self.attachments = attachments
        self.id = id; self.prompt = prompt; self.startedAt = startedAt
        self.endedAt = endedAt; self.outcome = outcome; self.summary = summary
    }
}

/// Turns the agent's closing message into one plain line for the log.
public enum ChangeLogSummary {
    public static let limit = 280

    public static func clean(_ raw: String) -> String {
        var text = raw
        let rules: [(String, String)] = [
            (#"```[^\n]*\n?"#, " "),                // fence lines
            (#"!?\[([^\]]*)\]\([^)]*\)"#, "$1"),     // links and images keep their text
            (#"(?m)^\s{0,3}(#{1,6}|[-*+]|>|\d+\.)\s+"#, ""), // headings, bullets, quotes, numbering
            (#"`([^`\n]+)`"#, "$1"),                // code spans
            (#"(?<![\w*])(\*{1,3})(?!\*)(?=\S)(.+?)(?<=\S)\1(?![\w*])"#, "$2"), // paired * at word edges; 2*3*4, 2 ** 3 stay
            (#"(?<!\w)(_{1,3})(?=\S)(.+?)(?<=\S)\1(?!\w)"#, "$2"), // paired _ emphasis; snake_case stays
            (#"~~(?=\S)(.+?)(?<=\S)~~"#, "$1"),   // strikethrough
            (#"\s+"#, " "),
        ]
        for (pattern, template) in rules {
            text = text.replacingOccurrences(of: pattern, with: template, options: .regularExpression)
        }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count > limit else { return text }
        let cut = text.prefix(limit - 1).trimmingCharacters(in: .whitespaces)
        return cut + "…"
    }
}

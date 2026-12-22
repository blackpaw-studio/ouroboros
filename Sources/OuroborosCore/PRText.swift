// SPDX-License-Identifier: Apache-2.0
import Foundation

/// The words of a pull request from on-device edits: its branch name, title and body.
public enum PRText {
    public static let branchPrefix = "ouroboros/"
    public static let maxSlug = 40
    public static let maxTitle = 72
    /// Collisions try `-2` through this.
    public static let maxSuffix = 20
    /// GitHub refuses a body over 65 536 characters; this leaves room.
    public static let maxBody = 60_000
    public static let fallbackTitle = "Edits made on device with Ouroboros"
    static let signature = "Made on device with Ouroboros."
    static let maxPromptLength = 2_000

    /// `ouroboros/<yyyy-mm-dd>-<slug of the first prompt>`, the date in `timeZone` (the person's day).
    public static func branchName(firstPrompt: String?, now: Date, timeZone: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let day = calendar.dateComponents([.year, .month, .day], from: now)
        let date = String(format: "%04d-%02d-%02d", day.year ?? 0, day.month ?? 0, day.day ?? 0)
        return "\(branchPrefix)\(date)-\(slug(firstPrompt ?? ""))"
    }

    /// The name, then the name with `-2` … `-20`.
    public static func branchCandidates(_ name: String) -> [String] {
        [name] + (2...maxSuffix).map { "\(name)-\($0)" }
    }

    /// Lowercase ASCII letters and digits joined by single dashes, at most `maxSlug` long; "edit" when nothing is left.
    public static func slug(_ text: String) -> String {
        let folded = text.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: .init(identifier: "en_US_POSIX"))
        let words = folded.lowercased()
            .split(whereSeparator: { !($0.isASCII && ($0.isLetter || $0.isNumber)) })
        var slug = String(words.joined(separator: "-").prefix(maxSlug))
        while slug.hasSuffix("-") { slug.removeLast() }
        return slug.isEmpty ? "edit" : slug
    }

    /// The first line of the first prompt, at most `maxTitle` characters.
    public static func title(firstPrompt: String?) -> String {
        let line = (firstPrompt ?? "").split(whereSeparator: \.isNewline)
            .lazy.map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty }
        guard let line else { return fallbackTitle }
        return truncated(line, to: maxTitle)
    }

    public struct Body: Sendable {
        public let prompts: [String]
        public let changes: [FileChange]
        public let appName: String
        public let version: String
        public let build: String
        public let baseCommit: String

        public init(prompts: [String], changes: [FileChange], appName: String, version: String, build: String,
                    baseCommit: String) {
            self.prompts = prompts; self.changes = changes; self.appName = appName; self.version = version
            self.build = build; self.baseCommit = baseCommit
        }
    }

    /// The prompts in order, the files, the app's version and build, the commit it was built from, and the signature.
    /// Prompts are dropped from the end when the body would pass `maxBody`.
    public static func body(_ body: Body) -> String {
        let files = body.changes.map { "- `\($0.path)` (\($0.kind))" }.joined(separator: "\n")
        let tail = """

            ### Files
            \(files.isEmpty ? "None" : files)

            ### Build
            - \(body.appName) \(body.version) (\(body.build))
            - Built from \(body.baseCommit)

            \(signature)
            """
        var prompts: [String] = []
        let budget = maxBody - tail.count - 200
        var used = 0
        for (index, prompt) in body.prompts.enumerated() {
            let item = "\(index + 1). " + truncated(prompt.trimmingCharacters(in: .whitespacesAndNewlines), to: maxPromptLength)
                .replacingOccurrences(of: "\n", with: "\n   ")
            guard used + item.count + 1 <= budget else {
                prompts.append("…and \(body.prompts.count - index) more")
                break
            }
            prompts.append(item)
            used += item.count + 1
        }
        return "### Prompts\n" + (prompts.isEmpty ? "None" : prompts.joined(separator: "\n")) + "\n" + tail
    }

    private static func truncated(_ text: String, to limit: Int) -> String {
        guard text.count > limit else { return text }
        return text.prefix(limit - 1).trimmingCharacters(in: .whitespaces) + "…"
    }
}

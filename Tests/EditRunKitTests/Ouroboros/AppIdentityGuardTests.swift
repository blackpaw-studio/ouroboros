// SPDX-License-Identifier: Apache-2.0
import Foundation
import Testing

/// AgentKit's parts that take an `identity:` default to the original host app's, so one made without it would send that app's
/// links, background IDs, user agent or words. Every call in this package passes Ouroboros's.
///
/// Not scanned, because they default to Ouroboros's identity: `RunLink` and `AgentBackgroundCoordinator` (EditRunKit's own).
/// No files are exempt.
@Suite struct AppIdentityGuardTests {
    private static let repo = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    private static let folders = ["Sources/EditRunKit", "Sources/OuroborosCore", "Sources/OuroborosToolchain", "Sources/Ouroboros"]

    /// Every AgentKit call that takes `identity:` (AgentKit's `identity: AgentIdentity = AgentIdentity()` parameters).
    static let calls = ["URLSessionAssetFetcher(", "BackgroundIdentifiers.prefix(", "BackgroundDiagnostics.prefix(",
                        "AgentBackgroundNote.text(", "AgentNotificationPolicy(", "AgentChat(", "AgentDeepLinkRouter(",
                        "AgentDeepLink.url(", "AgentDeepLink.projectID(", "AgentRunner("]

    /// The argument list of each call to `name` in `text`, up to its closing parenthesis.
    static func arguments(of name: String, in text: String) -> [Substring] {
        var found: [Substring] = [], rest = text[...]
        while let range = rest.range(of: name) {
            let before = rest[..<range.lowerBound].last
            rest = rest[range.upperBound...]
            if let before, before.isLetter || before.isNumber || before == "_" { continue }   // part of a longer name
            var depth = 1, end = rest.startIndex
            while end < rest.endIndex, depth > 0 {
                if rest[end] == "(" { depth += 1 } else if rest[end] == ")" { depth -= 1 }
                end = rest.index(after: end)
            }
            found.append(rest[..<end])
        }
        return found
    }

    @Test func theScanFindsACallWithoutAnIdentity() {
        let text = "let a = AgentDeepLinkRouter()\nlet b = AgentDeepLinkRouter(identity: .ouroboros)\nlet c = MyAgentChat(x: f(1))"
        #expect(Self.arguments(of: "AgentDeepLinkRouter(", in: text).map { $0.contains("identity:") } == [false, true])
        #expect(Self.arguments(of: "AgentChat(", in: text).isEmpty)
    }

    @Test func everyIdentityTakingCallPassesOne() throws {
        var missing: [String] = [], seen = 0
        for folder in Self.folders {
            let root = Self.repo.appendingPathComponent(folder)
            let files = try #require(FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil))
                .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
            for file in files {
                let text = try String(contentsOf: file, encoding: .utf8)
                for name in Self.calls {
                    for arguments in Self.arguments(of: name, in: text) {
                        seen += 1
                        if !arguments.contains("identity:") { missing.append("\(file.lastPathComponent): \(name)…") }
                    }
                }
            }
        }
        #expect(seen > 0, "the package's sources are under \(Self.repo.path)")
        #expect(missing == [], "pass OuroborosAgentSetup.identity")
    }
}

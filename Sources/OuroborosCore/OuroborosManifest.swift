// SPDX-License-Identifier: Apache-2.0
import Foundation

/// What the build bundled beside the editable sources (`OuroborosSources/manifest.json`, written by
/// Scripts/write-ouroboros-manifest.py when the app sets `OUROBOROS_REPO`): the app's GitHub repo, the branch a pull
/// request targets, the commit the app was built from and each bundled file's path in the repo. Without one (the
/// demo), edits can be shared as a diff but not opened as a pull request.
public struct OuroborosManifest: Codable, Equatable, Sendable {
    public static let fileName = "manifest.json"
    public static let schemaVersion = 1

    public let schema: Int
    /// `<owner>/<name>` on GitHub.
    public let repo: String
    public let baseBranch: String
    /// The app repo's HEAD when it was built.
    public let baseCommit: String
    /// The bundled sources' folder, relative to the repo root ("" for the root itself). A file the agent adds goes here.
    public let sourcesRoot: String
    /// Each bundled file's name → its path in the repo.
    public let paths: [String: String]

    public init(schema: Int = schemaVersion, repo: String, baseBranch: String, baseCommit: String, sourcesRoot: String,
                paths: [String: String]) {
        self.schema = schema; self.repo = repo; self.baseBranch = baseBranch; self.baseCommit = baseCommit
        self.sourcesRoot = sourcesRoot; self.paths = paths
    }

    public static func decode(_ data: Data) throws -> OuroborosManifest {
        try JSONDecoder().decode(OuroborosManifest.self, from: data)
    }

    /// A file's path in the repo: the manifest's for a bundled file, else `<sourcesRoot>/<name>` (a file the agent added).
    public func repoPath(for name: String) -> String {
        paths[name] ?? (sourcesRoot.isEmpty ? name : "\(sourcesRoot)/\(name)")
    }

    // MARK: Validation

    /// The manifest when it describes exactly `bundledNames` with safe paths; nil otherwise.
    public func validated(bundledNames: Set<String>) -> OuroborosManifest? {
        validationProblem(bundledNames: bundledNames) == nil ? self : nil
    }

    /// Why the manifest can't be used with these bundled sources; nil when it can.
    public func validationProblem(bundledNames: Set<String>) -> String? {
        if schema != Self.schemaVersion { return "its schema is \(schema), not \(Self.schemaVersion)" }
        if !GitHubNames.isRepo(repo) { return "\(repo) isn't <owner>/<name>" }
        if !GitHubNames.isBranch(baseBranch) { return "\(baseBranch) isn't a branch name" }
        if !Self.isCommit(baseCommit) { return "\(baseCommit) isn't a commit" }
        if !sourcesRoot.isEmpty, !Self.isSafeRelativePath(sourcesRoot) { return "its sources root \(sourcesRoot) isn't safe" }
        if Set(paths.keys) != bundledNames { return "its files aren't the bundled sources" }
        if Set(paths.values).count != paths.count { return "two files share one repo path" }
        let prefix = sourcesRoot.isEmpty ? "" : "\(sourcesRoot)/"
        for (name, path) in paths.sorted(by: { $0.key < $1.key }) {
            guard Self.isSafeRelativePath(path), path.hasSuffix(".swift"), path.hasPrefix(prefix),
                  Self.components(of: path).last == name else {
                return "\(name)'s repo path \(path) isn't safe"
            }
        }
        return nil
    }

    /// 40 (SHA-1) or 64 (SHA-256) lowercase hex digits.
    static func isCommit(_ value: String) -> Bool {
        [40, 64].contains(value.count) && value.allSatisfy { $0.isHexDigit && !$0.isUppercase }
    }

    /// Relative, `/`-separated, with no empty, `.` or `..` component and no backslash or control character. Checked by
    /// Unicode scalar: a combining mark after `/` or `\` makes one Character that equals neither, but the scalar is still
    /// there on disk and on GitHub.
    static func isSafeRelativePath(_ path: String) -> Bool {
        guard path.unicodeScalars.allSatisfy({ $0 != "\\" && $0.value >= 0x20 && $0.value != 0x7F }) else { return false }
        return components(of: path).allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
    }

    /// `path` split at each `/` scalar (an empty path is one empty component).
    static func components(of path: String) -> [String] {
        path.unicodeScalars.split(separator: "/", omittingEmptySubsequences: false)
            .map { String(String.UnicodeScalarView($0)) }
    }

    // MARK: Loading

    public enum Loaded: Equatable, Sendable {
        /// The build bundled no manifest: no pull requests.
        case none
        case valid(OuroborosManifest)
        /// A manifest that can't be read or doesn't match the bundled sources; the reason is for the log.
        case unusable(String)

        public var manifest: OuroborosManifest? {
            if case .valid(let manifest) = self { manifest } else { nil }
        }
    }

    /// The manifest in the bundled sources' folder, checked against the bundled file names.
    public static func load(from folder: URL, bundledNames: Set<String>) -> Loaded {
        let file = folder.appendingPathComponent(fileName)
        guard FileManager.default.fileExists(atPath: file.path) else { return .none }
        do {
            let manifest = try decode(Data(contentsOf: file))
            if let problem = manifest.validationProblem(bundledNames: bundledNames) { return .unusable(problem) }
            return .valid(manifest)
        } catch {
            return .unusable("it can't be read: \(error.localizedDescription)")
        }
    }
}

/// GitHub's naming rules, as far as a pull request needs them.
enum GitHubNames {
    /// `<owner>/<name>`: an owner of 1–39 letters, digits and single inner hyphens; a name of 1–100 letters, digits,
    /// `.`, `_` and `-` that isn't `.` or `..`.
    static func isRepo(_ value: String) -> Bool {
        let parts = value.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return false }
        let owner = parts[0], name = parts[1]
        let ownerOK = (1...39).contains(owner.count) && owner.allSatisfy { $0.isASCIIAlphanumeric || $0 == "-" }
            && owner.first != "-" && owner.last != "-" && !owner.contains("--")
        let nameOK = (1...100).contains(name.count)
            && name.allSatisfy { $0.isASCIIAlphanumeric || $0 == "." || $0 == "_" || $0 == "-" }
            && name != "." && name != ".."
        return ownerOK && nameOK
    }

    /// git's branch name rules (`git check-ref-format --branch`), plus no leading `-`.
    static func isBranch(_ value: String) -> Bool {
        let forbidden: Set<Character> = [" ", "~", "^", ":", "?", "*", "[", "\\"]
        guard !value.isEmpty, value != "@", !value.hasPrefix("-"), !value.hasPrefix("/"), !value.hasSuffix("/"),
              !value.hasSuffix("."), !value.hasSuffix(".lock"), !value.contains(".."), !value.contains("@{"),
              !value.contains("//"),
              !value.contains(where: { forbidden.contains($0) || $0.asciiValue.map { $0 < 0x20 || $0 == 0x7F } == true })
        else { return false }
        return value.split(separator: "/").allSatisfy { !$0.hasPrefix(".") && !$0.hasSuffix(".lock") }
    }
}

extension Character {
    var isASCIIAlphanumeric: Bool { isASCII && (isLetter || isNumber) }
}

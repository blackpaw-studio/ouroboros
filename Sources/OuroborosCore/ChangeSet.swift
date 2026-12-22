// SPDX-License-Identifier: Apache-2.0
import Foundation

/// One file a pull request changes, by its repo path, with what the build bundled and what the last good edit holds.
public enum FileChange: Equatable, Sendable {
    case modified(path: String, bundled: String, edited: String)
    case added(path: String, contents: String)
    case deleted(path: String, bundled: String)

    public var path: String {
        switch self {
        case .modified(let path, _, _), .added(let path, _), .deleted(let path, _): path
        }
    }

    public var kind: String {
        switch self {
        case .modified: "modified"
        case .added: "added"
        case .deleted: "deleted"
        }
    }
}

/// The bundled sources and the last good edit's files as repo changes. Only the editable set can change: a bundled file
/// at its manifest path, or a new flat `.swift` file under the sources root.
public enum ChangeSet {
    /// Anything bigger is refused before a single request (GitHub's contents API limits, and a sign of a runaway edit).
    public static let maxFileBytes = 1_000_000

    public enum Rejection: Error, Equatable, LocalizedError {
        case invalidName(String)
        case reservedName(String)
        case outsideEditableSet(String)
        case tooLarge(String)

        public var errorDescription: String? {
            switch self {
            case .invalidName(let name): "\(name.isEmpty ? "A file with no name" : name) isn't a Swift file name a pull request can hold."
            case .reservedName(let name): "\(name) is Ouroboros's own file and never goes in a pull request."
            case .outsideEditableSet(let name): "\(name) isn't one of the app's editable files."
            case .tooLarge(let path): "\(path) is over 1 MB, too big to send."
            }
        }
    }

    /// Every file whose content differs, in repo path order; empty when the edits match the bundled sources.
    public static func make(bundled: [SourceFile], edited: [SourceFile],
                            manifest: OuroborosManifest) throws(Rejection) -> [FileChange] {
        let before = Dictionary(bundled.map { ($0.name, $0.contents) }, uniquingKeysWith: { first, _ in first })
        let after = Dictionary(edited.map { ($0.name, $0.contents) }, uniquingKeysWith: { first, _ in first })
        var changes: [FileChange] = []
        for name in Set(before.keys).union(after.keys).sorted() {
            let old = before[name], new = after[name]
            guard old != new else { continue }
            let path = try editablePath(of: name, isBundled: old != nil, manifest: manifest)
            if let new, new.utf8.count > maxFileBytes { throw .tooLarge(path) }
            switch (old, new) {
            case (let old?, let new?): changes.append(.modified(path: path, bundled: old, edited: new))
            case (nil, let new?): changes.append(.added(path: path, contents: new))
            case (let old?, nil): changes.append(.deleted(path: path, bundled: old))
            case (nil, nil): break
            }
        }
        return changes.sorted { $0.path < $1.path }
    }

    /// A bundled file's manifest path, or a new file's path under the sources root.
    private static func editablePath(of name: String, isBundled: Bool,
                                     manifest: OuroborosManifest) throws(Rejection) -> String {
        guard isFlatSwiftName(name) else { throw .invalidName(name) }
        guard name != WorkingCopy.entryFileName else { throw .reservedName(name) }
        if isBundled {
            guard let path = manifest.paths[name] else { throw .outsideEditableSet(name) }
            return path
        }
        let path = manifest.repoPath(for: name)
        guard OuroborosManifest.isSafeRelativePath(path), !manifest.paths.values.contains(path) else {
            throw .outsideEditableSet(name)
        }
        return path
    }

    /// One visible path component ending in `.swift`, in printable ASCII. Checked byte by byte: a combining mark after `/`
    /// or `\` makes one Character that equals neither, but the byte is still there on disk and on GitHub.
    static func isFlatSwiftName(_ name: String) -> Bool {
        let bytes = name.utf8
        return name.hasSuffix(".swift") && bytes.count > ".swift".utf8.count && bytes.first != UInt8(ascii: ".")
            && bytes.allSatisfy { (0x20..<0x7F).contains($0) && $0 != UInt8(ascii: "/") && $0 != UInt8(ascii: "\\") }
    }
}

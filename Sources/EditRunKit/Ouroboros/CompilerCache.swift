// SPDX-License-Identifier: Apache-2.0
import Foundation

/// The compiler's module cache as it is on disk, for telling a cold compile from a warm one. What this process has
/// compiled says nothing about that: the cache outlives the process, and an update makes it useless while its files stay.
///
/// A build that finishes marks the cache with what it was built for (`identity`: the app, its SDK and compiler) and how
/// many modules it held. Only a cache that still matches its mark is warm.
public struct CompilerCache: Sendable {
    public struct NotAModuleCache: Error {}

    static let markFileName = "ouroboros-complete.json"
    private static let folderPrefix = "ModuleCache-"
    private static let moduleExtensions: Set<String> = ["pcm", "swiftmodule"]

    private let folder: URL
    private let identity: String

    public init(folder: URL, identity: String) { self.folder = folder; self.identity = identity }

    private var markFile: URL { folder.appendingPathComponent(Self.markFileName) }
    private struct Mark: Codable { let identity: String; let modules: Int }

    /// Read it before a build starts: the build fills the cache as it goes.
    public func state() -> GateRecord.Cache {
        let modules = moduleCount()
        guard modules > 0 else { return .cold }
        guard let mark = (try? Data(contentsOf: markFile)).flatMap({ try? JSONDecoder().decode(Mark.self, from: $0) }),
              mark.identity == identity, modules >= mark.modules else { return .partial }
        return .warm
    }

    /// After a build that compiled and succeeded: every module these sources need is there.
    public func markComplete() {
        let modules = moduleCount()
        guard modules > 0, let data = try? JSONEncoder().encode(Mark(identity: identity, modules: modules)) else { return }
        try? data.write(to: markFile, options: .atomic)
    }

    /// Deletes the cache, so the next compile is cold. The caller keeps builds out meanwhile. The mark goes first: a
    /// delete that is cut short leaves a partial cache, never one that looks warm.
    public func empty() throws {
        guard folder.lastPathComponent.hasPrefix(Self.folderPrefix) else { throw NotAModuleCache() }
        let fm = FileManager.default
        if fm.fileExists(atPath: markFile.path) { try fm.removeItem(at: markFile) }
        if fm.fileExists(atPath: folder.path) { try fm.removeItem(at: folder) }
    }

    private func moduleCount() -> Int {
        guard let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil) else { return 0 }
        return files.reduce(0) { $0 + (($1 as? URL).map { Self.moduleExtensions.contains($0.pathExtension) } == true ? 1 : 0) }
    }
}

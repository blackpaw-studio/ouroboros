// SPDX-License-Identifier: Apache-2.0
import AgentKit
import EditRunKit
import Foundation

/// One edit's build: the working copy's files in their order plus the generated entry, compiled as module `EditN` into
/// `EditN.dylib` with install name `@rpath/EditN.dylib`. The toolchain glue runs the arguments; this only plans them.
public struct EditCompilePlan: Equatable, Sendable {
    public let edit: ReloadEdit
    /// The snapshot folder: diagnostics paths under it are working-copy names.
    public let sourcesFolder: URL
    /// The working copy's files (copied into `sourcesFolder`, in `fileOrder`), then the entry.
    public let sources: [URL]
    /// One object, or one per source when `options.threads` splits code generation.
    public let objectURLs: [URL]
    public let libraryURL: URL
    /// The app's frameworks and language settings (`EditCompileOptions`); `.none` for an app built on the SDK alone.
    public let options: BuildOptions

    public init(edit: ReloadEdit, sourcesFolder: URL, sources: [URL], buildFolder: URL, options: BuildOptions = .none) {
        self.edit = edit
        self.sourcesFolder = sourcesFolder
        self.sources = sources
        self.options = options
        objectURLs = options.threads == nil
            ? [buildFolder.appendingPathComponent(edit.objectFileName)]
            : sources.indices.map { buildFolder.appendingPathComponent("\(edit.moduleName).\($0).o") }
        libraryURL = buildFolder.appendingPathComponent(edit.fileName)
    }

    /// Copies the working copy into a fresh `buildRoot/EditN/src` and writes the entry beside it. Throws AgentKit's
    /// `PreviewSnapshotError.halfTyped` when a file would crash the compiler.
    public static func prepare(edit: ReloadEdit, workingCopy: WorkingCopy, entrySource: String,
                               buildRoot: URL, options: BuildOptions = .none) throws -> EditCompilePlan {
        let folder = buildRoot.appendingPathComponent(edit.moduleName, isDirectory: true)
        let src = folder.appendingPathComponent("src", isDirectory: true)
        try? FileManager.default.removeItem(at: folder)
        let copied = try workingCopy.store.snapshotSources(of: try workingCopy.projectID(), to: src)
        let entry = src.appendingPathComponent(WorkingCopy.entryFileName)
        try Data(entrySource.utf8).write(to: entry, options: .atomic)
        return EditCompilePlan(edit: edit, sourcesFolder: src, sources: copied + [entry], buildFolder: folder,
                               options: options)
    }

    public func frontendArgs(env: BuildEnvironment, settings: BuildSettings) throws -> [String] {
        try BuildArgs.frontend(sources: sources, moduleName: edit.moduleName, env: env, outputs: objectURLs.map(\.path),
                               settings: settings, options: options)
    }

    public func linkArgs(env: BuildEnvironment) -> [String] {
        BuildArgs.linkDylib(objects: objectURLs.map(\.path), installName: edit.installName, output: libraryURL.path,
                            env: env, options: options)
    }

    /// The working copy as this build compiled it (the snapshot, so later writes by the agent don't leak in).
    public func snapshotFiles() throws -> [SourceFile] {
        try sources.dropLast().map {
            SourceFile(name: $0.lastPathComponent, contents: try String(contentsOf: $0, encoding: .utf8))
        }
    }
}

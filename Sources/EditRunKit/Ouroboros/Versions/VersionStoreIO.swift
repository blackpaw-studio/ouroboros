// SPDX-License-Identifier: Apache-2.0
import Foundation

/// The disk calls the version store makes, so a test can stop it after any one of them.
public struct VersionStoreIO: Sendable {
    public var read: @Sendable (URL) throws -> Data
    /// Writes a whole file or nothing. The folder must exist.
    public var write: @Sendable (Data, URL) throws -> Void
    public var createDirectory: @Sendable (URL) throws -> Void
    /// Copies a folder to a new one, without the given relative paths. See `ContainerCopy.copy`.
    public var copyTree: @Sendable (URL, URL, Set<String>) throws -> Void
    /// One rename. It never merges into or replaces a folder that has anything in it.
    public var move: @Sendable (URL, URL) throws -> Void
    /// Exchanges two folders in one step.
    public var exchange: @Sendable (URL, URL) throws -> Void
    /// Deletes a file, a folder, or a link itself.
    public var remove: @Sendable (URL) throws -> Void
    /// The hash of an app's executable. It reads the whole file, so it is the one call here that takes long.
    public var executableHash: @Sendable (URL) throws -> String

    public static let live = VersionStoreIO(
        read: { try Data(contentsOf: $0) },
        write: { try $0.write(to: $1, options: .atomic) },
        createDirectory: { try FileManager.default.createDirectory(at: $0, withIntermediateDirectories: true) },
        copyTree: { try ContainerCopy.copy($0, to: $1, excluding: $2) },
        move: { source, destination in try posix { rename(source.path, destination.path) } },
        exchange: { a, b in try posix { renamex_np(a.path, b.path, UInt32(RENAME_SWAP)) } },
        remove: { try FileManager.default.removeItem(at: $0) },
        executableHash: { MachOHash.sha256Hex(of: try Data(contentsOf: $0, options: .mappedIfSafe)) })
}

/// Runs a call that returns 0 on success and sets `errno` otherwise.
func posix(_ call: () -> Int32) throws {
    guard call() == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
}

extension VersionStoreIO {
    static let temporaryPrefix = ".tmp-"
    static let trashPrefix = ".trash-"

    static func temporaryURL(in folder: URL) -> URL { folder.appendingPathComponent("\(temporaryPrefix)\(UUID().uuidString)") }

    /// Takes an entry out of sight with one rename, then deletes it. A delete that fails is left to `sweep`.
    func discard(_ url: URL, trashIn folder: URL) throws {
        guard DiskEntry.kind(url) != nil else { return }
        let trash = folder.appendingPathComponent("\(Self.trashPrefix)\(UUID().uuidString)")
        try move(url, trash)
        try? remove(trash)
    }

    /// Deletes what an interrupted save or delete left directly in `folder`. Only while neither is under way.
    func sweep(_ folder: URL) {
        for name in DiskEntry.names(in: folder) where name.hasPrefix(Self.temporaryPrefix) || name.hasPrefix(Self.trashPrefix) {
            try? remove(folder.appendingPathComponent(name))
        }
    }
}

/// Looks at the disk without following a link at the end of the path.
enum DiskEntry {
    static func kind(_ url: URL) -> FileAttributeType? { attributes(url)?[.type] as? FileAttributeType }
    static func isFolder(_ url: URL) -> Bool { kind(url) == .typeDirectory }
    static func isFile(_ url: URL) -> Bool { kind(url) == .typeRegular }

    /// What a real folder holds; nothing for a link, a missing folder or an unreadable one.
    static func names(in folder: URL) -> [String] {
        isFolder(folder) ? (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] : []
    }

    private static func attributes(_ url: URL) -> [FileAttributeKey: Any]? { try? FileManager.default.attributesOfItem(atPath: url.path) }
}

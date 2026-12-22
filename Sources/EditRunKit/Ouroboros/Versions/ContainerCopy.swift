// SPDX-License-Identifier: Apache-2.0
import Foundation

public enum ContainerCopyError: Error, Equatable, Sendable {
    /// The folder to copy or exchange is missing, or is a link.
    case notAFolder
    /// Nothing tells whether the exchange happened. Both folders are left as they are.
    case unknownExchange
}

/// Copies the calculator's data container. The guest owns what is in it, so nothing there is trusted: a link is copied as
/// a link, never followed, and anything that isn't a file, folder or link is left out.
public enum ContainerCopy {
    /// Marks a copy that `ReplacedData` put into a container. It means nothing in any other copy.
    static let markerName = ".ouroboros-exchange"
    /// Left out of a version's data copy. LiveContainer makes the folders it needs again at launch.
    public static let excluded: Set<String> = ["Library/Caches", "tmp", "SystemData", "Library/Logs/Appwright", markerName]

    /// Copies `source` to `destination`, which must not exist. Files are copy-on-write clones. A failure can leave part of
    /// the copy behind, so copy to a temporary name.
    public static func copy(_ source: URL, to destination: URL, excluding: Set<String> = Self.excluded) throws {
        guard DiskEntry.isFolder(source) else { throw ContainerCopyError.notAFolder }
        try copyFolder(source, to: destination, path: "", excluding: excluding)
    }

    private static func copyFolder(_ source: URL, to destination: URL, path: String, excluding: Set<String>) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: destination, withIntermediateDirectories: false)
        for name in try fm.contentsOfDirectory(atPath: source.path) {
            let relative = path.isEmpty ? name : "\(path)/\(name)"
            guard !excluding.contains(relative) else { continue }
            let from = source.appendingPathComponent(name), to = destination.appendingPathComponent(name)
            switch try fm.attributesOfItem(atPath: from.path)[.type] as? FileAttributeType {
            case .typeDirectory?: try copyFolder(from, to: to, path: relative, excluding: excluding)
            case .typeRegular?: try cloneFile(from, to: to)
            case .typeSymbolicLink?:
                try fm.createSymbolicLink(atPath: to.path, withDestinationPath: fm.destinationOfSymbolicLink(atPath: from.path))
            default: continue
            }
        }
    }

    /// Whether `copy` holds what copying `source` now would give. False when either can't be read.
    static func isCurrent(_ copy: URL, of source: URL, excluding: Set<String> = Self.excluded) -> Bool {
        (try? isSame(copy, source, path: "", excluding: excluding)) ?? false
    }

    private static func isSame(_ a: URL, _ b: URL, path: String, excluding: Set<String>) throws -> Bool {
        let fm = FileManager.default
        func entries(_ folder: URL) throws -> [String: FileAttributeType] {
            try fm.contentsOfDirectory(atPath: folder.path).reduce(into: [:]) { found, name in
                guard !excluding.contains(path.isEmpty ? name : "\(path)/\(name)"),
                      let type = DiskEntry.kind(folder.appendingPathComponent(name)),
                      [.typeDirectory, .typeRegular, .typeSymbolicLink].contains(type) else { return }
                found[name] = type
            }
        }
        let names = try entries(a)
        guard names == (try entries(b)) else { return false }
        return try names.allSatisfy { name, type in
            let a = a.appendingPathComponent(name), b = b.appendingPathComponent(name)
            switch type {
            case .typeDirectory: return try isSame(a, b, path: path.isEmpty ? name : "\(path)/\(name)", excluding: excluding)
            case .typeSymbolicLink: return try fm.destinationOfSymbolicLink(atPath: a.path) == fm.destinationOfSymbolicLink(atPath: b.path)
            default: return fm.contentsEqual(atPath: a.path, andPath: b.path)
            }
        }
    }

    private static func cloneFile(_ source: URL, to destination: URL) throws {
        do { try posix { clonefile(source.path, destination.path, UInt32(CLONE_NOFOLLOW)) } } catch let error as POSIXError
            where error.code == .ENOTSUP || error.code == .EXDEV {
            try FileManager.default.copyItem(at: source, to: destination)
        }
    }
}

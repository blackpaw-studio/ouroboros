// SPDX-License-Identifier: Apache-2.0
import CryptoKit
import EditRunKit
import Foundation

/// Where the compiler keeps the modules it builds from the SDK and the app's interfaces: `caches/ModuleCache-<target>-
/// <sdk>-<app build>`, beside the per-process `Build/` folder (`BuildFolders` wipes only that one). The first compile
/// of an app build fills it (about a minute for a real app) and later launches of that build reuse it. A new app build
/// (new interfaces, maybe a new compiler) or SDK gets a fresh folder, so nothing it compiles reads stale modules.
public enum EditModuleCache {
    public static let prefix = "ModuleCache-"

    public static func url(caches: URL, target: String, sdkVersion: String, appBuild: String) -> URL {
        let base = ModuleCachePath.url(caches: caches, target: target, sdkVersion: sdkVersion)
        return caches.appendingPathComponent("\(base.lastPathComponent)-\(appBuild)", isDirectory: true)
    }

    /// A short, stable name for an app build from its stamps (`ToolchainInfo.stamps`: version, binary, resources and
    /// frameworks, each changing with every install of a new build).
    public static func key(stamps: [String]) -> String {
        let digest = SHA256.hash(data: Data(stamps.joined(separator: "\n").utf8))
        return digest.prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    /// Deletes every other module cache in `caches` (earlier builds and SDKs, never read again). Best effort: one that
    /// can't be removed is tried again at the next compile.
    public static func removeOthers(in caches: URL, keeping current: URL, fileManager fm: FileManager = .default) {
        let names = (try? fm.contentsOfDirectory(atPath: caches.path)) ?? []
        for name in names where name.hasPrefix(prefix) && name != current.lastPathComponent {
            try? fm.removeItem(at: caches.appendingPathComponent(name))
        }
    }
}

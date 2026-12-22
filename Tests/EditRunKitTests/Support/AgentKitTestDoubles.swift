// SPDX-License-Identifier: Apache-2.0
import Foundation
@testable import AgentKit
@testable import EditRunKit

// Copies of test doubles that live with their suites in AgentKitTests (PackageStoreTests, AssetURLGuardTests,
// AssetDownloaderTests, ClaudeRequestTests); the tests that stay here use them too.

/// A source whose archives are built in memory; counts how often each tag is downloaded.
final class FakePackageSource: PackageSource, @unchecked Sendable {
    private let lock = NSLock()
    var archives: [String: [UInt8]] = [:]
    private(set) var downloads: [String] = []
    var tagList: [PackageTag] = []
    var failure: PackageSourceError?

    func tags(of identity: PackageIdentity) async throws -> [PackageTag] { tagList }

    func archive(of identity: PackageIdentity, tag: PackageTag, to file: URL) async throws {
        lock.lock(); downloads.append("\(identity.id)@\(tag.name)"); lock.unlock()
        if let failure { throw failure }
        guard let bytes = archives[tag.name] else { throw PackageSourceError.notFound(identity) }
        try Data(bytes).write(to: file)
    }

    static func archive(_ files: [String: String], root: String, commit: String? = nil) -> [UInt8] {
        var tar = TarBuilder()
        if let commit { tar.addPax(["comment": commit], global: true) }
        tar.add("\(root)/", kind: .directory)
        for (path, text) in files.sorted(by: { $0.key < $1.key }) { tar.add("\(root)/\(path)", text) }
        return GzipBuilder.tarGz(tar.finished())
    }
}

struct FakeResolver: HostResolving {
    var table: [String: [IPAddress]] = [:]
    func resolve(_ host: String) async throws -> [IPAddress] {
        guard let result = table[host] else { throw CocoaError(.fileNoSuchFile) }
        return result
    }
}

func chunkStream(_ chunks: [Data], thenFail error: (any Error)? = nil, hang: Bool = false) -> AsyncThrowingStream<Data, Error> {
    AsyncThrowingStream { continuation in
        for chunk in chunks { continuation.yield(chunk) }
        if let error { continuation.finish(throwing: error) } else if !hang { continuation.finish() }
    }
}

/// A public address, so a download passes the peer check unless a test says otherwise.
let publicPeer = IPAddress.parseLiteral("93.184.216.34")!

let sentinelKey = "sk-ant-TEST-SENTINEL"

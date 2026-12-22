// SPDX-License-Identifier: Apache-2.0
@testable import AgentKit
import Foundation
import Testing
@testable import EditRunKit

@Suite struct HostSourceTests {
    private let dir = FileManager.default.temporaryDirectory.appendingPathComponent("host-source-\(UUID().uuidString)")

    init() throws { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }

    private func snapshot(_ names: [String]) throws -> [URL] {
        try names.map { name in
            let url = dir.appendingPathComponent(name)
            try Data("// project \(name)".utf8).write(to: url)
            return url
        }
    }

    @Test func noHostSourcesLeavesTheSnapshotAlone() throws {
        let urls = try snapshot(["App.swift", "Keys.swift"])
        #expect(try HostSource.install([], into: dir, after: urls) == urls)
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted() == ["App.swift", "Keys.swift"])
    }

    @Test func hostSourcesAreWrittenAndListedAfterTheProjectsFiles() throws {
        let urls = try snapshot(["App.swift", "Keys.swift"])
        let host = HostSource(name: "__Host.swift", contents: "enum Host {}")
        let all = try HostSource.install([host], into: dir, after: urls)
        #expect(all.map(\.lastPathComponent) == ["App.swift", "Keys.swift", "__Host.swift"])
        #expect(try String(contentsOf: dir.appendingPathComponent("__Host.swift"), encoding: .utf8) == "enum Host {}")
    }

    @Test func aProjectFileOfTheSameNameLosesToTheHost() throws {
        let urls = try snapshot(["App.swift", "__Host.swift"])
        let all = try HostSource.install([HostSource(name: "__Host.swift", contents: "enum Host {}")], into: dir, after: urls)
        #expect(all.map(\.lastPathComponent) == ["App.swift", "__Host.swift"])
        #expect(try String(contentsOf: dir.appendingPathComponent("__Host.swift"), encoding: .utf8) == "enum Host {}")
    }

    @Test func theSourceDigestCountsHostSources() throws {
        func digest(_ contents: String) throws -> String {
            let all = try HostSource.install([HostSource(name: "__Host.swift", contents: contents)], into: dir, after: snapshot(["App.swift"]))
            return SourceDigest.compute(files: try all.map { ($0.lastPathComponent, try Data(contentsOf: $0)) }, salt: [])
        }
        #expect(try digest("a") != digest("b"))
    }

    // MARK: The calculator's source

    @Test func theNameIsReservedAgainstEveryFileOperation() throws {
        let store = OuroborosAgentSetup.store(root: dir.appendingPathComponent("Projects"))
        let project = try store.create(name: "Calc")
        for name in [OuroborosHost.fileName, OuroborosHost.fileName.lowercased()] {
            #expect(throws: ProjectStoreError.self) { try store.addFile(project.id, name: name) }
            #expect(throws: ProjectStoreError.self) { try store.write(file: name, contents: "enum Ouroboros {}", in: project.id) }
            #expect(throws: ProjectStoreError.self) { try store.read(file: name, in: project.id) }
            #expect(throws: ProjectStoreError.self) { try store.renameFile(project.id, from: "ContentView.swift", to: name) }
            #expect(throws: ProjectStoreError.self) { try store.projectPath(name) }
        }
        #expect(throws: ProjectStoreError.self) { try store.projectPath("Tests/\(OuroborosHost.fileName)") }
    }

    @Test func theSourceDeclaresTheRequestCallAndWritesTheFixedFileInTheCaptureFolder() {
        let source = OuroborosHost.source
        #expect(source.name == OuroborosHost.fileName)
        #expect(source.contents.contains("enum Ouroboros"))
        #expect(source.contents.contains("static func requestEdit()"))
        #expect(source.contents.contains(OuroborosHost.requestsEnvironmentKey))
        #expect(source.contents.contains(EditRequestGate.fileName))
    }
}

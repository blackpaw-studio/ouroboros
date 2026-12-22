// SPDX-License-Identifier: Apache-2.0
@testable import AgentKit
import Foundation
@testable import EditRunKit

struct DiskDied: Error {}

extension VersionStoreIO {
    static let noSpace = POSIXError(.ENOSPC)
    /// A full disk: nothing can be added. What is there can still be read, moved and deleted.
    static var full: VersionStoreIO {
        var io = live
        io.write = { _, _ in throw noSpace }
        io.createDirectory = { _ in throw noSpace }
        io.copyTree = { _, _, _ in throw noSpace }
        return io
    }
}

/// A calculator project, a version store beside it, and helpers to build apps and containers.
struct VersionFixture {
    static let bundleID = "studio.test.calc"
    let root: URL
    let projects: ProjectStore
    let project: Project
    let snapshots: AgentSnapshotStore
    let storeRoot: URL
    let store: VersionStore

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("VersionTests-\(UUID().uuidString)")
        projects = OuroborosAgentSetup.store(root: root.appendingPathComponent("Documents"))
        project = try projects.create(name: "Calc")
        snapshots = AgentSnapshotStore(store: projects, projectID: project.id)
        storeRoot = root.appendingPathComponent("Ouroboros")
        store = VersionStore(root: storeRoot, bundleID: Self.bundleID, snapshots: snapshots)
    }

    /// The same files under another root: much quicker than setting them up again.
    init(copying other: VersionFixture) throws {
        let copy = other.root.deletingLastPathComponent().appendingPathComponent("VersionTests-\(UUID().uuidString)")
        try posix { clonefile(other.root.path, copy.path, 0) }
        root = copy
        projects = OuroborosAgentSetup.store(root: root.appendingPathComponent("Documents"))
        project = other.project
        snapshots = AgentSnapshotStore(store: projects, projectID: project.id)
        storeRoot = root.appendingPathComponent("Ouroboros")
        store = VersionStore(root: storeRoot, bundleID: Self.bundleID, snapshots: snapshots)
    }

    func cleanUp() { try? FileManager.default.removeItem(at: root) }

    /// The same files opened again, as after a relaunch.
    func reopened(io: VersionStoreIO = .live) -> VersionStore {
        VersionStore(root: storeRoot, bundleID: Self.bundleID, snapshots: snapshots, io: io)
    }

    /// A built app whose executable and build number say which version it is.
    func makeApp(build: Int) throws -> URL {
        let app = root.appendingPathComponent("builds/\(build)/\(Self.bundleID).app")
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        let info: [String: Any] = ["CFBundleExecutable": "Calc", "CFBundleVersion": "\(build)"]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: app.appendingPathComponent("Info.plist"))
        try Data("binary \(build)".utf8).write(to: app.appendingPathComponent("Calc"))
        return app
    }

    func setSource(_ text: String) throws { try projects.write(file: "ContentView.swift", contents: text, in: project.id) }
    func source() throws -> String { try projects.read(file: "ContentView.swift", in: project.id) }

    /// The project's own files with `text` as the calculator's code.
    func seed(_ text: String) throws -> CalculatorSeed {
        CalculatorSeed(files: try projects.load(project.id).fileOrder.map {
            .init(name: $0, contents: $0 == "ContentView.swift" ? text : try projects.read(file: $0, in: project.id))
        })
    }

    func draft(build: Int, parent: Int? = nil, isOriginal: Bool = false) throws -> VersionDraft {
        VersionDraft(prompt: "prompt \(build)", summary: "summary \(build)", date: Date(timeIntervalSince1970: Double(build)),
                     parent: parent, app: try makeApp(build: build), isOriginal: isOriginal)
    }

    /// Saves and promotes version `n`, made from `parent` (the version before it when not given).
    func add(_ n: Int, parent: Int? = nil, source: String? = nil, isOriginal: Bool = false) throws {
        try setSource(source ?? "source \(n)")
        try store.saveCandidate(draft(build: n, parent: parent ?? (n > 0 ? n - 1 : nil), isOriginal: isOriginal))
        try store.promote(as: n)
    }

    func entry(_ n: Int) -> URL { storeRoot.appendingPathComponent("versions/\(n)") }
    var candidate: URL { storeRoot.appendingPathComponent("candidate") }
    var stateFile: URL { storeRoot.appendingPathComponent("state.json") }

    /// The state as a finished promote would have written it.
    func setState(current: Int, next: Int) throws {
        try FileManager.default.createDirectory(at: storeRoot, withIntermediateDirectories: true)
        try Data(#"{"current":\#(current),"next":\#(next)}"#.utf8).write(to: stateFile)
    }

    /// The app is there with everything in it, but isn't the one that was saved.
    func spoilApp(of n: Int) throws { try Data("rotten".utf8).write(to: app(n).appendingPathComponent("Calc")) }

    /// Versions up to `count`, each made from the one before and current in the end. Only version 0 was ever built: the rest
    /// are clones of it with a record of their own.
    func cloneVersionZero(upTo count: Int) throws {
        let first = try JSONDecoder().decode(VersionRecord.self, from: Data(contentsOf: entry(0).appendingPathComponent("version.json")))
        for n in 1..<count {
            try posix { clonefile(entry(0).path, entry(n).path, 0) }
            let record = VersionRecord(prompt: "prompt \(n)", summary: "", date: first.date, parent: n - 1, buildNumber: n,
                                       executableHash: first.executableHash)
            try JSONEncoder().encode(record).write(to: entry(n).appendingPathComponent("version.json"))
        }
        try setState(current: count - 1, next: count)
    }

    func app(_ n: Int) -> URL { entry(n).appendingPathComponent("app/\(Self.bundleID).app") }

    /// Promotes with every write failing but renames working, as on a full disk: the entry moves, the state doesn't change.
    func promoteOnFullDisk(as n: Int) {
        var io = VersionStoreIO.live
        io.write = { _, _ in throw DiskDied() }
        try? reopened(io: io).promote(as: n)
    }

    func makeContainer(_ files: [String: String]) throws -> URL {
        let container = root.appendingPathComponent("Data/\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: container, withIntermediateDirectories: true)
        for (path, text) in files { try put(text, at: path, in: container) }
        return container
    }

    func put(_ text: String, at path: String, in folder: URL) throws {
        let url = folder.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    /// Temporary and trash folders left anywhere in the store.
    func leftovers() -> [String] {
        let walker = FileManager.default.enumerator(atPath: storeRoot.path)
        return (walker?.allObjects as? [String] ?? []).filter { path in
            let name = (path as NSString).lastPathComponent
            return name.hasPrefix(".tmp-") || name.hasPrefix(".trash-")
        }
    }
}

extension VersionStore {
    /// The versions that can be launched, oldest first: those listed that aren't damaged inside either.
    func usable() -> [Version] { listed().filter { record(for: .version($0.number)) != nil } }
}

func isOnDisk(_ url: URL) -> Bool { (try? FileManager.default.attributesOfItem(atPath: url.path)) != nil }
func textOnDisk(_ url: URL) -> String? { try? String(contentsOf: url, encoding: .utf8) }

/// Disk calls that work for a number of steps and then all fail, cleanup included, as when the app is killed there.
final class DyingDisk: @unchecked Sendable {
    private let lock = NSLock()
    private var remaining: Int
    private(set) var died = false

    init(stepsBeforeDeath: Int) { remaining = stepsBeforeDeath }

    func step() throws {
        try lock.withLock {
            guard remaining > 0 else { died = true; throw DiskDied() }
            remaining -= 1
        }
    }

    var io: VersionStoreIO {
        let live = VersionStoreIO.live
        var io = live
        io.write = { try self.step(); try live.write($0, $1) }
        io.createDirectory = { try self.step(); try live.createDirectory($0) }
        io.copyTree = { source, destination, excluded in
            do { try self.step() } catch {
                // A copy is many small steps: leave it half done.
                try? live.createDirectory(destination)
                throw error
            }
            try live.copyTree(source, destination, excluded)
        }
        io.move = { try self.step(); try live.move($0, $1) }
        io.exchange = { try self.step(); try live.exchange($0, $1) }
        io.remove = { try self.step(); try live.remove($0) }
        return io
    }
}

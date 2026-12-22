// SPDX-License-Identifier: Apache-2.0
import Foundation
import Testing
@testable import EditRunKit

/// A driver on a manual clock, with a compiler and a guest the test finishes by hand. `log` has every save, build,
/// launch and stop in order.
@MainActor
final class PreviewDriverFixture {
    final class Builder: PreviewBuilding {
        fileprivate(set) var targets: [PreviewSession.Target] = []
        fileprivate var log: (String) -> Void = { _ in }
        private var running: CheckedContinuation<PreviewBuildAttempt<String>, Never>?
        var isBuilding: Bool { running != nil }

        func build(_ target: PreviewSession.Target) async -> PreviewBuildAttempt<String> {
            targets.append(target)
            log("build \(target.file)#\(target.index)")
            return await withCheckedContinuation { running = $0 }
        }

        func finish(_ attempt: PreviewBuildAttempt<String>) {
            running?.resume(returning: attempt)
            running = nil
        }
    }

    final class Launcher: PreviewLaunching {
        fileprivate var log: (String) -> Void = { _ in }
        private var guest: (draw: @MainActor () -> Void, end: CheckedContinuation<GuestSession.ExitReason, Never>)?

        func launch(_ product: String, onDrawn: @escaping @MainActor () -> Void) async -> GuestSession.ExitReason {
            log("launch \(product)")
            end(.replaced)
            return await withCheckedContinuation { guest = (onDrawn, $0) }
        }

        func stopGuest() {
            log("stop")
            end(.stopped)
        }

        func draw() { guest?.draw() }

        func end(_ reason: GuestSession.ExitReason) {
            guest?.end.resume(returning: reason)
            guest = nil
        }
    }

    struct TimedOut: Error {}

    let clock = ManualClock()
    let builder = Builder()
    let launcher = Launcher()
    let markerFile: URL
    let driver: PreviewDriver<String>
    private let saving: Saving

    @MainActor private final class Saving {
        var succeeds = true
        var log: [String] = []
    }

    var log: [String] { saving.log }
    var saveSucceeds: Bool {
        get { saving.succeeds }
        set { saving.succeeds = newValue }
    }
    var isMarked: Bool { FileManager.default.fileExists(atPath: markerFile.path) }

    init(afterCrash: Bool = false) throws {
        markerFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("preview-driver-\(UUID().uuidString)")
            .appendingPathComponent("preview-build")
        if afterCrash {
            try FileManager.default.createDirectory(at: markerFile.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try Data().write(to: markerFile)
        }
        let saving = Saving()
        self.saving = saving
        driver = PreviewDriver(clock: clock, builder: builder, launcher: launcher,
                               crashMarker: PreviewCrashMarker(file: markerFile),
                               save: {
                                   saving.log.append("save")
                                   return saving.succeeds
                               })
        builder.log = { saving.log.append($0) }
        launcher.log = { saving.log.append($0) }
    }

    deinit { try? FileManager.default.removeItem(at: markerFile.deletingLastPathComponent()) }

    /// `A.swift` with one preview per name.
    func file(_ names: String...) -> PreviewFile { file(names) }

    func file(_ names: [String]) -> PreviewFile {
        PreviewFile(path: "A.swift", source: names.map { "#Preview(\"\($0)\") { Text(\"\") }" }.joined(separator: "\n"))
    }

    /// Opens `file` and gets its first build on screen.
    func goLive(_ file: PreviewFile) async throws {
        driver.open(file)
        try await until("the first build") { builder.isBuilding }
        builder.finish(.built("first"))
        try await until("the first launch") { log.last == "launch first" }
    }

    /// Lets the driver's tasks run until `condition` holds. The limit only ends a test that has already failed.
    func until(_ what: String, _ condition: () -> Bool) async throws {
        let limit = ContinuousClock.now + .seconds(5)
        while !condition() {
            guard ContinuousClock.now < limit else {
                Issue.record("Never happened: \(what). Log: \(log)")
                throw TimedOut()
            }
            await Task.yield()
        }
    }
}

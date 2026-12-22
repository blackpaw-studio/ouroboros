// SPDX-License-Identifier: Apache-2.0
#if os(iOS) && (DEBUG || OUROBOROS_E2E)   // the simulator E2E; never in a shipped build
import AgentKit
import AgentKitUI
import EditRunKit
import Foundation
import os
import OuroborosCore
import OuroborosToolchain
import UIKit

/// The simulator E2E (Scripts/sim-demo-e2e.sh runs it on the demo), driven by launch arguments. Compiled into DEBUG
/// builds, or any build with the `OUROBOROS_E2E` condition.
/// - `-ouroboros-e2e`: a scripted agent (AgentKit's `ScriptedBackend`) edits the app through the sheet's own chat
///   (AgentKitUI's view model, so a request takes the same path as a tap on Send), the real compiler, signer and loader. Each build is recorded with the saved value and the app's probe
///   (`OuroborosE2EProbe`) read before and after it, then `result.json` (`OuroborosE2EObservations`),
///   `verdict.json` (with `pullRequestOffered`: whether Settings offers a pull request), `shared.diff` (the diff Share
///   gives, when there is one) and `DONE` are written to `Documents/ouroboros-e2e/`.
///   - `-ouroboros-e2e-script <file>`: the app's script (`OuroborosE2EScript` JSON); without it, the demo's:
///     (a) a red title and a reset button, (b) an edit that doesn't compile and its fix, (c) ten more edits.
///   - `-ouroboros-e2e-pause`: before the first request (`AT-0`) and after each build (`AT-<n>`), once the screen
///     settled, the run waits for `GO-<n>` in the same folder, so the script can take screenshots and drive the app.
///     While it waits, a URL written to `OPEN` is opened by the app itself (`UIApplication.open`, so through its scene
///     delegate, without the system's "Open in…?" prompt a link from outside gets) and the file is removed.
/// - `-ouroboros-e2e-report`: after startup, `report.json` says which edit is on screen and `edits.diff` holds the
///   shared diff; then `REPORTED`.
/// - `-ouroboros-e2e-revert`: after startup, Revert, then `revert.json` and `REVERTED`.
/// `-ouroboros-e2e-key <key>` names the saved value (default `tapCount`, the demo's counter).
enum OuroborosE2E {
    enum Mode { case run, report, revert }

    static var mode: Mode? {
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("-ouroboros-e2e") { return .run }
        if arguments.contains("-ouroboros-e2e-report") { return .report }
        if arguments.contains("-ouroboros-e2e-revert") { return .revert }
        return nil
    }

    private static func argument(after flag: String) -> String? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count else { return nil }
        return arguments[index + 1]
    }

    static var storedKey: String { argument(after: "-ouroboros-e2e-key") ?? "tapCount" }
    static var pauses: Bool { ProcessInfo.processInfo.arguments.contains("-ouroboros-e2e-pause") }

    /// The saved value set before the first edit; every edit must leave it alone.
    static let storedValue = 7
    /// Long enough for an edit to be confirmed on screen (`OuroborosSession.confirmDelay`).
    static let settle: Duration = .seconds(2)
    /// How long a pause waits for the script's `GO-<n>` before the run goes on without it (and fails).
    static let pauseLimit: Duration = .seconds(600)
    static let model = ModelMetadataTable.newestOpusID
    static var folder: URL { URL.documentsDirectory.appendingPathComponent("ouroboros-e2e", isDirectory: true) }

    static func write(_ value: some Encodable, to name: String) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(value).write(to: folder.appendingPathComponent(name), options: .atomic)
    }

    static func mark(_ name: String) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: folder.appendingPathComponent(name).path, contents: Data())
    }

    /// Ouroboros couldn't start: every mode's markers go down at once with the reason, so the script fails fast.
    static func failStartup(_ reason: String) {
        let failure = E2EVerdictFile(passed: false, failures: ["Ouroboros didn't start: \(reason)"], buildsOnScreen: 0,
                                     lastEdit: nil, timingsMs: [], minMs: nil, maxMs: nil, peakFootprintMB: 0, backendRequests: 0,
                                     pullRequestOffered: false)
        try? write(failure, to: "verdict.json")
        for marker in ["DONE", "REPORTED", "REVERTED"] { mark(marker) }
    }

    // MARK: The script

    /// The app's script (`-ouroboros-e2e-script`), else the demo's.
    static func script() throws -> OuroborosE2EScript {
        guard let path = argument(after: "-ouroboros-e2e-script") else { return DemoScript.script }
        return try OuroborosE2EScript.decode(Data(contentsOf: URL(fileURLWithPath: path)))
    }

    /// The Ouroboros Demo's script: it rewrites the demo's `ContentView.swift`.
    enum DemoScript {
        static let moreEdits = 10

        static var script: OuroborosE2EScript {
            var requests = [
                OuroborosE2EScript.Request(prompt: "Make the title red and add a reset button.", turns: [
                    write(ContentViewSource.make(subtitle: "Red title, reset button."), .change),
                    .init(text: "The title is red and there's a reset button.")]),
                OuroborosE2EScript.Request(prompt: "Show the edit number under the title.", turns: [
                    write(ContentViewSource.make(subtitle: "Edit 2", broken: true), .broken),
                    write(ContentViewSource.make(subtitle: "Edit 2"), .fix),
                    .init(text: "Fixed the typo; the edit number shows under the title.")]),
            ]
            requests += (1...moreEdits).map { n in
                OuroborosE2EScript.Request(prompt: "Change the subtitle to say step \(n).", turns: [
                    write(ContentViewSource.make(subtitle: "Step \(n) of \(moreEdits)."), .change),
                    .init(text: "The subtitle says step \(n).")])
            }
            return OuroborosE2EScript(requests: requests)
        }

        /// A turn that writes ContentView.swift and builds.
        private static func write(_ contents: String, _ kind: OuroborosE2EScript.Kind) -> OuroborosE2EScript.Turn {
            let input = JSONValue.object(["name": .string("ContentView.swift"), "contents": .string(contents)])
            return .init(tools: [.init(name: "write_file", input: input),
                                 .init(name: OuroborosE2EScript.buildToolName, input: .object([:]))],
                         build: kind)
        }
    }

    /// The demo's root view as the scripted agent writes it: red title, the saved counter, a reset button.
    enum ContentViewSource {
        static func make(subtitle: String, broken: Bool = false) -> String {
            """
            import SwiftUI

            struct ContentView: View {
                @AppStorage("tapCount") private var tapCount = 0

                var body: some View {
                    ZStack {
                        Theme.background.ignoresSafeArea()
                        VStack(alignment: .leading, spacing: 28) {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("Ouroboros Demo")
                                    .font(Theme.titleFont)
                                    .foregroundStyle(\(broken ? "redd" : ".red"))
                                Text("\(subtitle)")
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                            }
                            CounterCard(count: $tapCount)
                            Button("Reset", role: .destructive) { tapCount = 0 }
                                .buttonStyle(.bordered)
                            Spacer()
                        }
                        .padding(24)
                    }
                }
            }

            """
        }
    }
}

/// The app's own state for the E2E to hold steady across every swap: the app registers a probe (for the models and
/// values it shares with every edit), and the run reads it before each build and after the new screen settled
/// (`OuroborosE2EObservations.Edit.probeBefore`).
@MainActor
public enum OuroborosE2EProbe {
    static var probe: (@MainActor () -> [String: String])?

    /// Replaces any earlier probe. Call it before `Ouroboros { … }` starts.
    public static func register(_ probe: @escaping @MainActor () -> [String: String]) {
        self.probe = probe
    }

    static func read() -> [String: String]? { probe?() }
}

/// The agent's build tool, with `prepare` before every build and every result handed to `observe` before the agent
/// sees it.
struct E2ERecordingBuilder: AgentBuilding {
    let inner: any AgentBuilding
    let prepare: @Sendable () async -> Void
    let observe: @Sendable (AgentBuildResult) async -> Void

    func build(projectID: UUID) async -> AgentBuildResult {
        await prepare()
        let result = await inner.build(projectID: projectID)
        await observe(result)
        return result
    }
}

/// Runs the scripted chat and records what each build did to the screen, the saved value and the app's probe.
@MainActor
final class E2EDriver {
    let script: OuroborosE2EScript
    let backend: ScriptedBackend
    private var kinds: [OuroborosE2EObservations.Edit.Kind]
    private var builds: [OuroborosE2EObservations.Edit] = []
    private var problems: [String] = []
    private var probeBefore: [String: String]?
    private let peak = PeakMemory()
    private let screenEdit: @MainActor () -> Int?
    private let timing: @MainActor (Int) -> Double?
    /// At the end: whether Settings offers a pull request, and the diff Share gives.
    private let edits: @MainActor () -> (pullRequestOffered: Bool, diffFile: URL?)

    init(script: OuroborosE2EScript, screenEdit: @escaping @MainActor () -> Int?,
         timing: @escaping @MainActor (Int) -> Double?,
         edits: @escaping @MainActor () -> (pullRequestOffered: Bool, diffFile: URL?)) {
        self.script = script
        backend = ScriptedBackend(script.turns(model: OuroborosE2E.model).map { .turn($0) })
        kinds = script.buildKinds
        self.screenEdit = screenEdit
        self.timing = timing
        self.edits = edits
    }

    /// Just before a build: the app's state as the build found it, and a fresh peak-memory window.
    func prepare() {
        probeBefore = OuroborosE2EProbe.read()
        peak.beginWindow()
    }

    func record(_ result: AgentBuildResult) async {
        let buildPeak = peak.endWindow()
        let kind = kinds.isEmpty ? .change : kinds.removeFirst()
        let screen = screenEdit()
        let (name, message, diagnostics): (OuroborosE2EObservations.Edit.Result, String?, Int) = switch result {
        case .succeeded: (.succeeded, nil, 0)
        case .failed(let errors): (.failed, nil, errors.count)
        case .unavailable(let text): (.unavailable, text, 0)
        @unknown default: (.unavailable, "unrecognised build result", 0)
        }
        try? await Task.sleep(for: OuroborosE2E.settle)   // the new screen's first frames, and its own saves
        builds.append(.init(kind: kind, result: name, message: message, diagnosticCount: diagnostics, screenEdit: screen,
                           storedValue: UserDefaults.standard.integer(forKey: OuroborosE2E.storedKey),
                           totalMs: name == .succeeded ? screen.flatMap(timing) : nil,
                           probeBefore: probeBefore, probeAfter: OuroborosE2EProbe.read(),
                           peakFootprintMB: Double(buildPeak) / 1_048_576))
        await pause(builds.count)
    }

    /// Sends each request through the view model, as the composer does, and waits it out.
    func run(_ model: AgentChatViewModel) async {
        try? FileManager.default.removeItem(at: OuroborosE2E.folder)
        UserDefaults.standard.set(OuroborosE2E.storedValue, forKey: OuroborosE2E.storedKey)
        peak.start()
        try? await Task.sleep(for: OuroborosE2E.settle)
        await pause(0)
        for request in script.requests {
            let before = model.chat.thread?.requests.count ?? 0
            guard model.send(request.prompt, staged: []) else {
                let why = model.lastError ?? (model.needsKey ? "no key" : model.unusableReason ?? "the chat refused it")
                problems.append("\(request.prompt) couldn't be sent: \(why)")
                continue
            }
            await model.waitForRequest()
            let requests = model.chat.thread?.requests ?? []
            let summary = requests.count > before ? requests.last : nil
            if let runner = model.chat.currentRunner, case .succeeded? = runner.outcome, summary != nil { continue }
            let ending = summary.map { "\($0.outcome)\($0.outcomeDetail.map { ": \($0)" } ?? "")" } ?? "without a summary"
            problems.append("\(request.prompt) ended \(ending)\(model.lastError.map { " (\($0))" } ?? "")")
        }
        try? await Task.sleep(for: OuroborosE2E.settle)
        finish()
    }

    /// With `-ouroboros-e2e-pause`: `AT-<n>`, then wait for the script's `GO-<n>`.
    private func pause(_ n: Int) async {
        guard OuroborosE2E.pauses else { return }
        let go = OuroborosE2E.folder.appendingPathComponent("GO-\(n)")
        OuroborosE2E.mark("AT-\(n)")
        let clock = ContinuousClock()
        let deadline = clock.now + OuroborosE2E.pauseLimit
        let open = OuroborosE2E.folder.appendingPathComponent("OPEN")
        while !FileManager.default.fileExists(atPath: go.path) {
            guard clock.now < deadline else { return problems.append("pause \(n): no GO-\(n) from the script") }
            if let text = try? String(contentsOf: open, encoding: .utf8) {
                try? FileManager.default.removeItem(at: open)
                if let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
                   await UIApplication.shared.open(url) == false {
                    problems.append("pause \(n): the app couldn't open \(url)")
                }
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    private func finish() {
        let observations = OuroborosE2EObservations(expectedStoredValue: OuroborosE2E.storedValue, edits: builds)
        let verdict = OuroborosE2EVerdict.judge(observations, requiredEditsOnScreen: script.requiredEditsOnScreen)
        let timings = builds.compactMap(\.totalMs)
        let shared = edits()
        let report = E2EVerdictFile(passed: verdict.passed && problems.isEmpty, failures: verdict.failures + problems,
                                    buildsOnScreen: builds.filter { $0.kind != .broken && $0.result == .succeeded }.count,
                                    lastEdit: screenEdit(), timingsMs: timings, minMs: timings.min(), maxMs: timings.max(),
                                    peakFootprintMB: Double(peak.stop()) / 1_048_576,
                                    backendRequests: backend.requests.count, pullRequestOffered: shared.pullRequestOffered)
        do {
            try OuroborosE2E.write(observations, to: "result.json")
            try OuroborosE2E.write(report, to: "verdict.json")
            if let diff = shared.diffFile {
                try FileManager.default.copyItem(at: diff, to: OuroborosE2E.folder.appendingPathComponent("shared.diff"))
            }
        } catch {
            Logger(subsystem: "Ouroboros", category: "e2e").error("e2e results not written: \(error.localizedDescription, privacy: .public)")
        }
        OuroborosE2E.mark("DONE")
    }
}

struct E2EVerdictFile: Codable {
    let passed: Bool
    let failures: [String]
    let buildsOnScreen: Int
    let lastEdit: Int?
    let timingsMs: [Double]
    let minMs: Double?
    let maxMs: Double?
    let peakFootprintMB: Double
    /// The requests the scripted backend received (its turns used).
    let backendRequests: Int
    /// Settings offered a pull request at the end (the build bundled a manifest and the edits changed something).
    let pullRequestOffered: Bool
}

/// The process's peak memory, sampled every few milliseconds on its own thread while the run lasts, overall and within
/// a window (one build).
final class PeakMemory: @unchecked Sendable {
    private struct State { var running = false; var peak: UInt64 = 0; var window: UInt64 = 0 }
    private let state = OSAllocatedUnfairLock(initialState: State())

    func start() {
        let now = ProcessMemory.footprintBytes
        state.withLock { $0 = State(running: true, peak: now, window: now) }
        Thread.detachNewThread { [self] in
            while state.withLock({ $0.running }) {
                let now = ProcessMemory.footprintBytes
                state.withLock { $0.peak = max($0.peak, now); $0.window = max($0.window, now) }
                Thread.sleep(forTimeInterval: 0.005)
            }
        }
    }

    func beginWindow() {
        let now = ProcessMemory.footprintBytes
        state.withLock { $0.window = now }
    }

    /// The peak since `beginWindow()`.
    func endWindow() -> UInt64 {
        let now = ProcessMemory.footprintBytes
        return state.withLock { max($0.window, now) }
    }

    func stop() -> UInt64 {
        let now = ProcessMemory.footprintBytes
        return state.withLock { $0.running = false; return max($0.peak, now) }
    }
}

struct E2EScreenReport: Codable {
    let screenEdit: Int?
    let lastGoodEdit: Int?
    let workingCopyMatchesBundled: Bool
    let notice: String?
}
#endif

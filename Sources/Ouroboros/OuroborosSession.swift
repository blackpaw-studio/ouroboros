// SPDX-License-Identifier: Apache-2.0
#if os(iOS)   // the SwiftUI layer sits on the iOS-only toolchain glue
import AgentKit
import AgentKitUI
import EditRunKit
import Foundation
import Observation
import os
import OuroborosCore
import OuroborosToolchain
import SwiftUI
import UIKit

/// Everything behind `Ouroboros { … }`: the startup plan, the edit on screen, the agent's chat, the SDK and the
/// certificate, Revert and the diff. One per app; `start()` does the work, so making one is cheap (SwiftUI may make
/// several while it settles the root view's state).
@MainActor @Observable
final class OuroborosSession {
    /// An edit's root view, on screen in place of the app's compiled one.
    struct ShownEdit {
        let number: Int
        let view: AnyView
    }

    /// How long an edit stays on screen before it counts as good (`EditHistory.confirmShown`). A crash before then
    /// means the edit never comes back at the next launch.
    static let confirmDelay: Duration = .seconds(1)

    let appName: String
    let urlScheme: String
    var isSheetPresented = false
    /// Settings, over the chat: from its gear, from the chat (a failed request that points at it) and when a request
    /// needs a key. Closing it clears the chat's `needsKey`, so the next keyless send asks again.
    var isSettingsPresented = false {
        didSet { if !isSettingsPresented { chatModel?.needsKey = false } }
    }
    /// Nil while the app's compiled root is on screen.
    private(set) var shown: ShownEdit?
    /// A build (or a revert) holds the compiler lock.
    private(set) var isBuilding = false
    /// Why editing is off altogether (no bundled sources, an unusable root type…); nil when it works.
    private(set) var problem: String?
    /// The latest thing to tell the person outside the chat (a failed revert, a last edit that couldn't come back).
    var notice: String?
    private(set) var lastTiming: EditTiming?
    /// The edits as a `.diff` file, for Share; nil when no edit has reached the screen since the bundled sources.
    /// With a manifest, its files carry their repo paths, so it applies at the repo root.
    private(set) var diffFile: URL?
    /// The edits began under an earlier build and can't be diffed (`EditHistory.Edits.outdated`): no diff, no pull request.
    private(set) var editsOutdated = false
    /// The pull request the edits would open; nil without a manifest, with no edit beyond what they began from, or when
    /// they are outdated.
    private(set) var pullRequest: PullRequestOffer?
    /// The GitHub token and the open action; nil when the build bundled no usable manifest (the demo).
    private(set) var pullRequests: PullRequestModel?
    var isPullRequestPresented = false
    /// Settings opens scrolled to its Edits section: for the DEBUG pull request row screenshot.
    private(set) var scrollsSettingsToEdits = false
    private(set) var certificates: OuroborosCertificates?
    private(set) var sdk: SDKLibrary?
    /// The agent's chat as the sheet shows it. The session owns it and its host (the model holds the host weakly), so
    /// closing the sheet never cancels an edit in flight.
    private(set) var chatModel: AgentChatViewModel?
    @ObservationIgnored private var chatHost: OuroborosChatHost?
    let keys: AgentKeysModel

    @ObservationIgnored private let rootType: Any.Type
    /// Nil: the root type made with no arguments (`EntrySource.rootName(of: rootType)`).
    @ObservationIgnored private let entry: EditEntry?
    /// Handed to every edit's entry (`EditEntry.factory`).
    @ObservationIgnored private let input: Any
    @ObservationIgnored private let compileOptions: EditCompileOptions
    @ObservationIgnored private var history: EditHistory?
    @ObservationIgnored private var bundled: [SourceFile] = []
    /// What the build says about the app's repo (`OuroborosSources/manifest.json`); nil without a usable one.
    @ObservationIgnored private var manifest: OuroborosManifest?
    /// The DEBUG pull request screenshots' offer (`-ouroboros-pr-demo`), kept over the real one.
    @ObservationIgnored private var pullRequestOverride: PullRequestOffer?
    @ObservationIgnored private let bundleID: String
    @ObservationIgnored private var builder: ReloadBuilder<LoadedRoot>?
    @ObservationIgnored private var hasStarted = false
    #if DEBUG || OUROBOROS_E2E
    @ObservationIgnored private var e2eDriver: E2EDriver?
    #endif
    private static let log = Logger(subsystem: "Ouroboros", category: "session")

    init(rootType: Any.Type, entry: EditEntry? = nil, input: Any = (), compileOptions: EditCompileOptions = .none,
         appName: String, urlScheme: String, bundleID: String = Bundle.main.bundleIdentifier ?? "Ouroboros") {
        self.rootType = rootType
        self.entry = entry
        self.input = input
        self.compileOptions = compileOptions
        self.appName = appName
        self.urlScheme = urlScheme
        self.bundleID = bundleID
        keys = AgentKeysModel(bundleID: bundleID)
    }

    /// Revert waits for a running build and for the agent: it would otherwise change the files under either.
    var canRevert: Bool { history != nil && !isBuilding && !(chatModel?.isBusy ?? false) }

    // MARK: Startup

    /// Settles the last run, sets up the toolchain and the chat, then puts the last good edit back on screen (loading
    /// its library, or building it again when the library is gone or won't load). Runs once.
    func start() async {
        guard !hasStarted else { return }
        hasStarted = true
        let certificates = OuroborosCertificates.live(urlScheme: urlScheme)
        self.certificates = certificates
        OuroborosLinks.registry.register { [weak certificates] url in certificates?.handleOpenURL(url) ?? false }
        let decision: StartupPlan.Decision
        do {
            decision = try setUp(certificates: certificates)
        } catch {
            problem = error.localizedDescription
            Self.log.error("Ouroboros is off: \(error.localizedDescription, privacy: .public)")
            #if DEBUG || OUROBOROS_E2E
            if OuroborosE2E.mode != nil { OuroborosE2E.failStartup(error.localizedDescription) }
            #endif
            return
        }
        refreshEdits()
        #if DEBUG || OUROBOROS_E2E
        if let sheet = DebugLaunch.sheet {
            isSettingsPresented = sheet == "settings"
            isSheetPresented = true
        }
        if let demo = PullRequestDemo.scene { showPullRequestDemo(demo) }
        #endif
        await apply(decision)
        #if DEBUG || OUROBOROS_E2E
        await runE2E()
        #endif
    }

    private func setUp(certificates: OuroborosCertificates) throws -> StartupPlan.Decision {
        let entry = try entry ?? .root(EntrySource.rootName(of: rootType))
        let entrySource = try EntrySource.make(entry)
        let buildOptions = try compileOptions.buildOptions(in: .main)
        guard let resources = Bundle.main.resourceURL else { throw SetupError.noBundledSources }
        let sources = resources.appendingPathComponent(BundledSources.folderName)
        let bundled = try BundledSources.read(from: sources)
        guard !bundled.isEmpty else { throw SetupError.noBundledSources }
        switch OuroborosManifest.load(from: sources, bundledNames: Set(bundled.map(\.name))) {
        case .valid(let manifest):
            self.manifest = manifest
            pullRequests = makePullRequestModel(manifest)
        case .unusable(let reason):
            Self.log.error("pull requests are off: the bundled manifest \(reason, privacy: .public)")
        case .none:
            break
        }
        // The history folder keeps its pre-rename name (`SelfEditing`) on purpose: installed apps keep their edit history.
        let history = EditHistory(root: URL.applicationSupportDirectory.appendingPathComponent("SelfEditing", isDirectory: true))
        let decision = try history.launch(bundled: bundled, manifest: manifest)
        self.history = history
        self.bundled = bundled

        let toolchain = try OuroborosToolchain.live()
        let builder = try ReloadBuilder.live(history: history, entrySource: entrySource, compileOptions: buildOptions,
                                             toolchain: toolchain,
                                             signer: OuroborosSigner(certificate: certificates.certificateSource),
                                             swap: { [weak self] edit, root in await self?.show(edit.number, root) })
        self.builder = builder
        let sdk = SDKLibrary.ouroboros(toolchain: toolchain)
        self.sdk = sdk
        CompilerLock.shared.onChange { [weak self] _ in
            Task { @MainActor in self?.buildLockChanged() }
        }
        var agentBuilder: any AgentBuilding = builder
        var scripted: (any AgentBackend)?
        var scriptedModel: AgentModel?
        #if DEBUG || OUROBOROS_E2E
        if OuroborosE2E.mode == .run {
            let driver = E2EDriver(script: try OuroborosE2E.script(), screenEdit: { [weak self] in self?.shown?.number },
                                   timing: { [weak self] in self?.timing(of: $0) },
                                   edits: { [weak self] in
                                       self?.refreshEdits()
                                       return (self?.pullRequest != nil, self?.diffFile)
                                   })
            agentBuilder = E2ERecordingBuilder(inner: builder, prepare: { [weak driver] in await driver?.prepare() },
                                               observe: { [weak driver] in await driver?.record($0) })
            scripted = driver.backend
            scriptedModel = ModelMetadataTable.resolve(provider: .anthropic, id: OuroborosE2E.model)
            e2eDriver = driver
        }
        #endif
        let host = makeHost(scriptedModel: scriptedModel)
        chatHost = host
        chatModel = try makeChatModel(history: history, builder: agentBuilder, entry: entry, scripted: scripted, host: host)
        return decision
    }

    /// The chat's host. `scriptedModel` (the DEBUG E2E) is the model every chat uses, with no key needed.
    private func makeHost(scriptedModel: AgentModel?) -> OuroborosChatHost {
        let keys = keys
        return OuroborosChatHost(chosenModel: { scriptedModel ?? keys.selectedModel },
                                   resolveModel: { keys.resolve($0.provider, $0.id) },
                                   hasKey: { keys.hasKey($0) }, isScripted: scriptedModel != nil,
                                   openSettings: { [weak self] in self?.isSettingsPresented = true },
                                   requestKey: { [weak self] _ in self?.isSettingsPresented = true },
                                   didFinish: { [weak self] in self?.refreshEdits() },
                                   chat: { [weak self] in self?.chatModel })
    }

    /// `scripted` replaces the provider backends (the DEBUG E2E). A saved chat that can't be read leaves the model
    /// `unusableReason`, which the chat shows with New Chat.
    private func makeChatModel(history: EditHistory, builder: any AgentBuilding, entry: EditEntry,
                               scripted: (any AgentBackend)?, host: OuroborosChatHost) throws -> AgentChatViewModel {
        let bundleID = Bundle.main.bundleIdentifier ?? "Ouroboros"
        let identity = AgentIdentity(appName: appName, linkScheme: urlScheme, backgroundTaskFallbackPrefix: "\(bundleID).agent.",
                                     logSubsystem: bundleID, webUserAgent: "\(appName.filter { !$0.isWhitespace })/1",
                                     keychainServicePrefix: "\(bundleID).agent")
        let prompt = OuroborosAgentPrompt.system(entry: entry, appName: appName, frameworks: compileOptions.frameworks)
        let keys = keys
        let model = OuroborosChat.makeModel(store: history.workingCopy.store, projectID: try history.workingCopy.projectID(),
                                              builder: builder, isKnownSymbol: { UIImage(systemName: $0) != nil },
                                              backend: { scripted ?? keys.backend(for: $0) },
                                              resolveModel: { keys.resolve($0, $1) },
                                              identity: identity, systemPrompt: prompt, host: host)
        model.load()
        return model
    }

    private func apply(_ decision: StartupPlan.Decision) async {
        guard let history else { return }
        switch decision {
        case .bundled:
            return
        case .loadLibrary(let good):
            switch EditLoader.load(history.lastGood.libraryURL(for: good)) {
            case .success(let root):
                show(good.number, root)
            case .failure(let message):
                // dlopen refusing is not a crash: the marker launch set for this edit must not drop it at the next launch.
                try? history.pending.clear()
                Self.log.error("last good edit \(good.number) didn't load: \(message.text, privacy: .public)")
                await rebuild(after: "Your last edit couldn't be loaded (\(message.text)).")
            }
        case .rebuild:
            await rebuild(after: nil)
        }
    }

    /// Builds the working copy (the last good edit's files) again; on failure the app's own view stays and says why.
    private func rebuild(after reason: String?) async {
        guard let builder, let history, let projectID = try? history.workingCopy.projectID() else { return }
        let result = await builder.build(projectID: projectID)
        let failure: String? = switch result {
        case .succeeded: nil
        case .failed(let errors): errors.first.map(\.message) ?? "It didn't compile."
        case .unavailable(let message): ReloadFailure.unmarked(message)
        @unknown default: "It didn't compile."
        }
        guard let failure else { return }
        notice = [reason, "Building your last edit again failed: \(failure) The original app is showing; ask the agent to "
                  + "build again once that is fixed."].compactMap { $0 }.joined(separator: " ")
    }

    // MARK: The edit on screen

    /// The builder's swap: the loaded edit's root replaces whatever is on screen.
    private func show(_ number: Int, _ root: LoadedRoot) {
        guard let view = root.makeRoot(input: input) as? AnyView else {
            notice = "Edit \(number) loaded but didn't give a view."
            return
        }
        shown = ShownEdit(number: number, view: view)
    }

    /// Called when edit `number` first appears; after `confirmDelay` on screen it becomes the last good edit. A newer
    /// edit (or a revert) replacing it first cancels the wait.
    func confirmAfterAppearing(_ number: Int) async {
        do { try await Task.sleep(for: Self.confirmDelay) } catch { return }
        guard shown?.number == number, let history else { return }
        do {
            try history.confirmShown(number)
        } catch {
            notice = "Edit \(number) couldn't be saved as the last good one: \(error.localizedDescription)"
        }
        refreshEdits()
    }

    private func buildLockChanged() {
        let held = CompilerLock.shared.isHeld
        isBuilding = held
        sdk?.buildRunningChanged(held)
        if !held { refreshEdits() }
    }

    // MARK: Revert, diff, timing

    /// Build start to swap for edit `number`, from the timing log.
    private func timing(of number: Int) -> Double? {
        guard let history else { return nil }
        return (try? EditTimingLog(file: history.timingFile).read())?.last { $0.edit == number }?.totalMs
    }

    /// Puts the bundled sources back and shows the app's own view. Refused while a build runs (the button is off then too).
    func revert() {
        guard let history else { return }
        do {
            try history.revert(bundled: bundled, manifest: manifest, lock: CompilerLock.shared)
            shown = nil
            notice = nil
        } catch let refusal as EditHistory.RevertError {
            notice = refusal.localizedDescription
        } catch {
            notice = "Revert failed: \(error.localizedDescription)"
        }
        refreshEdits()
    }

    /// Re-reads the last timing, rewrites the diff file from the last good edit and works out the pull request offer.
    func refreshEdits() {
        guard let history else { return }
        lastTiming = (try? EditTimingLog(file: history.timingFile).read())?.last
        let edits = (try? history.edits()) ?? .none
        editsOutdated = edits == .outdated
        let diff = (try? history.shareableDiff()) ?? ""
        diffFile = diff.isEmpty ? nil : writeDiff(diff)
        let prompts = chatModel?.chat.thread?.requests.map(\.prompt) ?? []
        pullRequest = pullRequestOverride ?? PullRequestOffer.make(manifest: manifest, edits: edits, prompts: prompts)
    }

    // MARK: Pull requests

    /// Opens a pull request from the edits as they are now; the sheet shows how it went.
    func openPullRequest(title: String) async {
        guard let pullRequests, let pullRequest else { return }
        await pullRequests.open(pullRequest, title: title)
    }

    private func makePullRequestModel(_ manifest: OuroborosManifest) -> PullRequestModel {
        let info = Bundle.main.infoDictionary ?? [:]
        let app = PullRequestModel.App(name: appName, version: info["CFBundleShortVersionString"] as? String ?? "?",
                                       build: info["CFBundleVersion"] as? String ?? "?")
        let session = GitHubClient.makeSession()
        let log = Logger(subsystem: "Ouroboros", category: "github")
        return PullRequestModel(manifest: manifest, tokens: KeychainGitHubToken(bundleID: bundleID), app: app,
                                makeClient: { token in
                                    GitHubClient(session: session, token: token, repo: manifest.repo,
                                                 log: { log.info("\($0, privacy: .public)") })
                                })
    }

    private func writeDiff(_ diff: String) -> URL? {
        // Kept as `SelfEditing/Share` on purpose, like the other on-device folder names.
        let folder = URL.cachesDirectory.appendingPathComponent("SelfEditing/Share", isDirectory: true)
        let name = appName.filter { $0.isLetter || $0.isNumber }
        let file = folder.appendingPathComponent("\(name.isEmpty ? "App" : name)-edits.diff")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data(diff.utf8).write(to: file, options: .atomic)
            return file
        } catch {
            Self.log.error("diff not written: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    #if DEBUG || OUROBOROS_E2E
    /// The E2E's launch modes (`OuroborosE2E`): the scripted run, or a report or a Revert after startup.
    private func runE2E() async {
        switch OuroborosE2E.mode {
        case .run?:
            guard let chatModel, let e2eDriver else { return OuroborosE2E.mark("DONE") }
            await e2eDriver.run(chatModel)
        case .report?:
            try? await Task.sleep(for: OuroborosE2E.settle)
            refreshEdits()
            writeE2EScreen(to: "report.json")
            if let diffFile { try? FileManager.default.copyItem(at: diffFile, to: OuroborosE2E.folder.appendingPathComponent("edits.diff")) }
            OuroborosE2E.mark("REPORTED")
        case .revert?:
            try? await Task.sleep(for: OuroborosE2E.settle)
            revert()
            writeE2EScreen(to: "revert.json")
            OuroborosE2E.mark("REVERTED")
        case nil:
            return
        }
    }

    private func writeE2EScreen(to name: String) {
        let report = E2EScreenReport(screenEdit: shown?.number, lastGoodEdit: (try? history?.lastGood.load())??.number,
                                     workingCopyMatchesBundled: (try? history?.workingCopy.files()) == bundled,
                                     notice: notice ?? problem)
        try? OuroborosE2E.write(report, to: name)
    }

    /// `-ouroboros-pr-demo <scene>`: Settings over the chat with a sample pull request, its sheet open on that scene
    /// (`PullRequestDemo`), and a token in memory only. For simulator screenshots; nothing is sent.
    private func showPullRequestDemo(_ scene: PullRequestDemo.Scene) {
        let manifest = PullRequestDemo.manifest
        let model = PullRequestModel(manifest: manifest, tokens: InMemoryGitHubToken(token: scene.hasToken ? "demo" : nil),
                                     app: .init(name: appName, version: "0.1", build: "4"),
                                     makeClient: { GitHubClient(session: PullRequestDemo.offlineSession, token: $0,
                                                                repo: manifest.repo, log: { _ in }) })
        if let phase = scene.phase { model.showForDemo(phase) }
        pullRequests = model
        pullRequestOverride = scene == .outdated ? nil : PullRequestDemo.offer
        pullRequest = pullRequestOverride
        if scene == .outdated { editsOutdated = true }
        isSettingsPresented = true
        isSheetPresented = true
        guard !scene.isSettingsOnly else { return scrollsSettingsToEdits = true }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.5))   // after Settings is up: a sheet can't open while another opens
            isPullRequestPresented = true
        }
    }

    /// `-ouroboros-sheet chat|settings` opens the sheet at launch, for simulator screenshots.
    enum DebugLaunch {
        static var sheet: String? {
            let arguments = ProcessInfo.processInfo.arguments
            guard let index = arguments.firstIndex(of: "-ouroboros-sheet"), index + 1 < arguments.count else { return nil }
            return arguments[index + 1]
        }
    }
    #endif

    enum SetupError: LocalizedError {
        case noBundledSources

        var errorDescription: String? {
            "This build has no editable sources. Add the Ouroboros bundle script as a build phase (bundle-ouroboros.sh)."
        }
    }
}
#endif

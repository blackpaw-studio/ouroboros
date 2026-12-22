// SPDX-License-Identifier: Apache-2.0
#if os(iOS)   // the toolchain and UIKit are iOS only; macOS builds this target empty of them for `swift test`
import AgentKit
import EditRunKit
import Foundation
import OuroborosCore

extension ReloadSteps where Entry == LoadedRoot {
    /// The real compiler, signer and loader. `swap` puts the loaded root on screen (the SwiftUI layer's job).
    public static func live(compiler: OuroborosCompiler, signer: OuroborosSigner,
                            swap: @escaping @Sendable (ReloadEdit, LoadedRoot) async -> Void) -> ReloadSteps<LoadedRoot> {
        ReloadSteps(compile: { plan, settings in await compiler.compile(plan, settings: settings) },
                    sign: { await signer.sign($0) },
                    load: { EditLoader.load($0) },
                    swap: swap,
                    nowMs: { Double(DispatchTime.now().uptimeNanoseconds) / 1_000_000 })
    }
}

extension ReloadBuilder where Entry == LoadedRoot {
    /// The agent's build tool for this app: builds into a fresh per-process folder under the toolchain's caches and
    /// holds `CompilerLock.shared` for each edit.
    public static func live(history: EditHistory, entrySource: String, compileOptions: BuildOptions = .none,
                            toolchain: OuroborosToolchain, signer: OuroborosSigner, lock: CompilerLock = .shared,
                            swap: @escaping @Sendable (ReloadEdit, LoadedRoot) async -> Void) throws -> ReloadBuilder<LoadedRoot> {
        ReloadBuilder(history: history, entrySource: entrySource, compileOptions: compileOptions,
                      buildRoot: try toolchain.buildRoot(), lock: lock,
                      steps: .live(compiler: OuroborosCompiler(toolchain: toolchain), signer: signer, swap: swap))
    }
}
#endif

// SPDX-License-Identifier: Apache-2.0
#if os(iOS)   // the toolchain and UIKit are iOS only; macOS builds this target empty of them for `swift test`
import AgentKit
import EditRunKit
import Foundation
import OuroborosCore
import ToolchainKit

/// Compiles one edit's plan (every working-copy file plus the entry) into `EditN.dylib` with the in-process frontend
/// and lld. The caller holds `CompilerLock` (`ReloadBuilder` takes it for the whole edit), so this never locks.
public struct OuroborosCompiler: Sendable {
    public let toolchain: OuroborosToolchain

    public init(toolchain: OuroborosToolchain) { self.toolchain = toolchain }

    public func compile(_ plan: EditCompilePlan, settings: BuildSettings) async -> CompileOutcome {
        let job = self
        return await withCheckedContinuation { continuation in
            // The toolchain calls block; they get their own thread rather than one of the shared pool's.
            Thread.detachNewThread { continuation.resume(returning: job.compileBlocking(plan, settings: settings)) }
        }
    }

    func compileBlocking(_ plan: EditCompilePlan, settings: BuildSettings) -> CompileOutcome {
        guard otc_link_can_run_again() != 0 else { return .unavailable(CompileStages.relinkMessage) }
        let folder = plan.libraryURL.deletingLastPathComponent()
        let env: BuildEnvironment
        let frontendArgs: [String]
        do {
            env = try toolchain.environment()
            frontendArgs = try plan.frontendArgs(env: env, settings: settings)
        } catch {
            return .unavailable(CompileStages.setupMessage(for: error))
        }
        let frontend = StageRunner.run("frontend", args: frontendArgs,
                                       logURL: folder.appendingPathComponent("frontend.log")) { otc_frontend($0, $1, $2) }
        guard frontend.run.exitCode == 0 else {
            return CompileStages.outcome(frontend: frontend.run, link: nil, library: plan.libraryURL)
        }
        let link = StageRunner.run("link", args: plan.linkArgs(env: env),
                                   logURL: folder.appendingPathComponent("link.log")) { otc_link($0, $1, $2) }
        for object in plan.objectURLs { try? FileManager.default.removeItem(at: object) }   // linked or not, nothing reads them again
        return CompileStages.outcome(frontend: frontend.run, link: link.run, library: plan.libraryURL)
    }
}
#endif

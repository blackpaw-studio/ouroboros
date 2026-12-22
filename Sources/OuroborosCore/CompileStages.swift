// SPDX-License-Identifier: Apache-2.0
import EditRunKit
import Foundation

/// One toolchain stage as it ran: its exit code and what it wrote to its own log.
public struct StageRun: Equatable, Sendable {
    public let exitCode: Int32
    public let log: String

    public init(exitCode: Int32, log: String) {
        self.exitCode = exitCode
        self.log = log
    }
}

/// Turns the compiler's and linker's runs into a `CompileOutcome`. Each stage keeps its own log, so a linker error reaches
/// the agent on its own instead of after the compiler's warnings, and an empty log still says which tool failed.
public enum CompileStages {
    /// The toolchain shim's code for a stage that couldn't start (thread, log file).
    public static let setupFailureCode: Int32 = 127
    /// `otc_link`'s code once lld has said it can't run again in this process.
    public static let relinkRefusedCode: Int32 = 126
    public static let relinkMessage = "Restart the app to build again."

    /// `link` is nil when the compiler failed and the link never ran.
    public static func outcome(frontend: StageRun, link: StageRun?, library: URL) -> CompileOutcome {
        if frontend.exitCode != 0 { return failure(frontend, tool: "compiler") }
        guard let link else { return .unavailable("The linker didn't run.") }
        if link.exitCode == relinkRefusedCode { return .unavailable(relinkMessage) }
        if link.exitCode != 0 { return failure(link, tool: "linker") }
        return .library(library)
    }

    /// Why a compile couldn't be set up, in words the agent can pass on: a missing SDK says how to get one.
    public static func setupMessage(for error: any Error) -> String {
        if case SDKLocatorError.notInstalled = error {
            return "No iOS SDK is installed. Download one, or import it from a Mac, in the SDK settings."
        }
        return error.localizedDescription
    }

    private static func failure(_ run: StageRun, tool: String) -> CompileOutcome {
        if run.exitCode == setupFailureCode { return .unavailable("The \(tool) couldn't start.") }
        let isSilent = run.log.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return .errors(log: isSilent ? "The \(tool) exited with code \(run.exitCode)." : run.log)
    }
}

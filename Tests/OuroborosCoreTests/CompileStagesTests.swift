// SPDX-License-Identifier: Apache-2.0
import EditRunKit
import Foundation
import Testing
@testable import OuroborosCore

struct CompileStagesTests {
    let library = URL(fileURLWithPath: "/tmp/Build/Edit3/Edit3.dylib")

    @Test func aLinkerErrorReachesTheAgentWithoutTheCompilersWarnings() {
        let frontend = StageRun(exitCode: 0, log: "/tmp/src/ContentView.swift:3:9: warning: unused variable 'x'\n")
        let link = StageRun(exitCode: 1, log: "ld: error: undefined symbol: _foo\n")

        let outcome = CompileStages.outcome(frontend: frontend, link: link, library: library)

        #expect(outcome == .errors(log: "ld: error: undefined symbol: _foo\n"))
    }

    @Test func aCompilerErrorIsTheCompilersLogAndTheLinkNeverRan() {
        let log = "/tmp/src/ContentView.swift:3:9: error: cannot find 'x' in scope\n"

        let outcome = CompileStages.outcome(frontend: StageRun(exitCode: 1, log: log), link: nil, library: library)

        #expect(outcome == .errors(log: log))
    }

    @Test func aSilentFailureStillNamesTheToolAndItsExitCode() {
        let compiler = CompileStages.outcome(frontend: StageRun(exitCode: 254, log: " \n"), link: nil, library: library)
        let linker = CompileStages.outcome(frontend: StageRun(exitCode: 0, log: ""), link: StageRun(exitCode: 1, log: ""),
                                           library: library)

        #expect(compiler == .errors(log: "The compiler exited with code 254."))
        #expect(linker == .errors(log: "The linker exited with code 1."))
    }

    @Test func aRefusedRelinkAsksForARestartInsteadOfBlamingTheCode() {
        let outcome = CompileStages.outcome(frontend: StageRun(exitCode: 0, log: ""),
                                            link: StageRun(exitCode: CompileStages.relinkRefusedCode, log: ""),
                                            library: library)

        #expect(outcome == .unavailable(CompileStages.relinkMessage))
    }

    @Test func aToolThatCouldNotStartIsUnavailableNotACodeError() {
        let outcome = CompileStages.outcome(frontend: StageRun(exitCode: CompileStages.setupFailureCode, log: ""),
                                            link: nil, library: library)

        guard case .unavailable = outcome else { Issue.record("got \(outcome)"); return }
    }

    @Test func bothStagesPassingGivesTheLibrary() {
        let outcome = CompileStages.outcome(frontend: StageRun(exitCode: 0, log: "warning: x\n"),
                                            link: StageRun(exitCode: 0, log: ""), library: library)

        #expect(outcome == .library(library))
    }

    @Test func aMissingSDKSaysHowToGetOne() {
        let message = CompileStages.setupMessage(for: SDKLocatorError.notInstalled("iphoneos"))

        #expect(message.contains("Download"))
        #expect(message.contains("Mac"))
    }

    @Test func anyOtherSetupErrorKeepsItsOwnText() {
        struct Broken: LocalizedError { var errorDescription: String? { "The disk is full." } }

        #expect(CompileStages.setupMessage(for: Broken()) == "The disk is full.")
    }
}

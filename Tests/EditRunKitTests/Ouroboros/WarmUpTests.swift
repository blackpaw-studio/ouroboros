// SPDX-License-Identifier: Apache-2.0
import Testing
@testable import EditRunKit

@Suite struct WarmUpTests {
    private func state(drawn: Bool = true, attempted: Bool = false, built: Bool = false, editing: Bool = false,
                       active: Bool = true) -> WarmUp.State {
        WarmUp.State(versionHasDrawn: drawn, hasWarmedUpThisProcess: attempted, hasBuiltThisProcess: built,
                     editIsInFlight: editing, appIsActive: active)
    }

    @Test func runsOnceTheVersionHasDrawn() {
        #expect(WarmUp.shouldRun(state()))
    }

    @Test func waitsForTheVersionToDraw() {
        #expect(!WarmUp.shouldRun(state(drawn: false)))
    }

    @Test func runsOnlyOncePerProcess() {
        #expect(!WarmUp.shouldRun(state(attempted: true)))
    }

    @Test func aBuildThatAlreadyRanHasWarmedTheCompiler() {
        #expect(!WarmUp.shouldRun(state(built: true)))
    }

    @Test func staysOutOfTheWayOfAnEdit() {
        #expect(!WarmUp.shouldRun(state(editing: true)))
    }

    @Test func doesNotCompileInTheBackground() {
        #expect(!WarmUp.shouldRun(state(active: false)))
    }
}

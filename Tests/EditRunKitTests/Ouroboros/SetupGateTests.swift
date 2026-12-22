// SPDX-License-Identifier: Apache-2.0
import Testing
@testable import EditRunKit

@Suite struct SetupGateTests {
    private func inputs(sdk: Bool = true, needsCertificate: Bool = true, certificate: Bool = true, key: Bool = true,
                        skippedKey: Bool = false, installed: Bool = false, build: SetupGate.FirstBuild = .idle) -> SetupGate.Inputs {
        SetupGate.Inputs(hasSDK: sdk, runtimeNeedsCertificate: needsCertificate, hasCertificate: certificate, hasAIKey: key,
                         skippedAIKey: skippedKey, hasInstalledVersion: installed, firstBuild: build)
    }

    @Test func missingSDKComesFirst() {
        #expect(SetupGate.step(inputs(sdk: false, certificate: false, key: false)) == .sdk)
    }

    @Test func missingCertificateComesAfterTheSDK() {
        #expect(SetupGate.step(inputs(certificate: false, key: false)) == .certificate)
    }

    @Test func aRuntimeThatNeedsNoCertificateSkipsThatStep() {
        #expect(SetupGate.step(inputs(needsCertificate: false, certificate: false)) == .build)
    }

    @Test func missingKeyAsksForOne() {
        #expect(SetupGate.step(inputs(key: false)) == .aiKey)
    }

    @Test func aSkippedKeyStillReachesTheBuild() {
        #expect(SetupGate.step(inputs(key: false, skippedKey: true)) == .build)
    }

    @Test func everythingInPlaceBuilds() {
        #expect(SetupGate.step(inputs()) == .build)
        #expect(SetupGate.step(inputs(build: .running)) == .build)
    }

    @Test func aFailedFirstBuildOffersRetryWithItsReason() {
        let step = SetupGate.step(inputs(build: .failed("compile error")))
        #expect(step == .buildFailed("compile error"))
    }

    @Test func aFailedBuildDoesNotHideAnEarlierMissingStep() {
        #expect(SetupGate.step(inputs(sdk: false, build: .failed("x"))) == .sdk)
    }

    @Test func anInstalledVersionGoesStraightToReady() {
        #expect(SetupGate.step(inputs(sdk: false, certificate: false, key: false, installed: true)) == .ready)
        #expect(SetupGate.step(inputs(installed: true, build: .failed("x"))) == .ready)
    }
}

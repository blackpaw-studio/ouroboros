// SPDX-License-Identifier: Apache-2.0
import Foundation
import Testing
@testable import EditRunKit

@Suite struct PreviewRunFoldersTests {
    @Test func namesAPreviewRunFolderAfterItsBuildNumber() {
        #expect(PreviewRunFolders.name(stamp: "2026", module: "Demo", buildNumber: 7, isPreview: true) == "2026-Demo-preview-b7")
        #expect(PreviewRunFolders.name(stamp: "2026", module: "Demo", buildNumber: 7, isPreview: false) == "2026-Demo-b7")
    }

    // A warm-up (BuildMode.warmUp) deletes its run folder when it ends, so its name must never be one a real build can have.

    @Test func aWarmUpFolderNeverTakesTheNameOfARealBuildsFolder() {
        let warm = PreviewRunFolders.warmUpName(stamp: "2026", module: "Demo", buildNumber: 7, token: "ab12cd34")
        for number in 0...20 {
            #expect(warm != PreviewRunFolders.name(stamp: "2026", module: "Demo", buildNumber: number, isPreview: false))
            #expect(warm != PreviewRunFolders.name(stamp: "2026", module: "Demo", buildNumber: number, isPreview: true))
        }
    }

    @Test func twoWarmUpsInTheSameSecondGetDifferentFolders() {
        #expect(PreviewRunFolders.warmUpName(stamp: "2026", module: "Demo", buildNumber: 7, token: "aaaaaaaa")
                != PreviewRunFolders.warmUpName(stamp: "2026", module: "Demo", buildNumber: 7, token: "bbbbbbbb"))
    }

    @Test func aWarmUpFolderIsNotAPreviewFolderAndPruningNeverNamesIt() {
        let warm = PreviewRunFolders.warmUpName(stamp: "2026", module: "Demo", buildNumber: 7, token: "ab12cd34")
        #expect(!PreviewRunFolders.isPreview(warm))
        let previews = (1...6).map { "2026-0\($0)-Demo-preview-b\($0)" }
        #expect(!PreviewRunFolders.toDelete(previews + [warm], keep: []).contains(warm))
        #expect(PreviewRunFolders.newestPackaged(previews + [warm]) { _ in true }.isDisjoint(with: [warm]))
    }

    @Test func keepsTheNewestThreeAndNeverTheLiveOne() {
        let names = (1...6).map { "2026-0\($0)-Demo-preview-b\($0)" } + ["2026-00-Demo-b1"]
        #expect(PreviewRunFolders.toDelete(names, keep: []) == ["2026-01-Demo-preview-b1", "2026-02-Demo-preview-b2", "2026-03-Demo-preview-b3"])
        #expect(PreviewRunFolders.toDelete(names, keep: ["2026-01-Demo-preview-b1"]) == ["2026-02-Demo-preview-b2", "2026-03-Demo-preview-b3"])
    }

    @Test func fewerThanFourDeletesNothing() {
        #expect(PreviewRunFolders.toDelete(["a-preview-b1", "b-preview-b2", "c-preview-b3"], keep: []).isEmpty)
    }

    @Test func theOnScreenPreviewSurvivesLaterFailedBuilds() {
        // b1 built and is on screen; b2–b4 failed on half-typed code but still made folders; b5 is starting.
        let names = (1...5).map { "2026-0\($0)-Demo-preview-b\($0)" }
        let packaged = PreviewRunFolders.newestPackaged(names) { $0 == "2026-01-Demo-preview-b1" }
        #expect(packaged == ["2026-01-Demo-preview-b1"])
        let keep = packaged.union(["2026-05-Demo-preview-b5"])
        let doomed = PreviewRunFolders.toDelete(names, keep: keep)
        #expect(!doomed.contains("2026-01-Demo-preview-b1"))
        #expect(doomed == ["2026-02-Demo-preview-b2"])
    }

    @Test func eachModuleKeepsItsOwnNewestPackagedFolder() {
        let names = ["2026-01-A-preview-b1", "2026-02-B-preview-b1", "2026-03-A-preview-b2", "2026-04-A-preview-b3"]
        let packaged = PreviewRunFolders.newestPackaged(names) { $0 != "2026-04-A-preview-b3" }
        #expect(packaged == ["2026-02-B-preview-b1", "2026-03-A-preview-b2"])
    }
}

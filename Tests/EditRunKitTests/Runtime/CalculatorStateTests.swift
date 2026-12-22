// SPDX-License-Identifier: Apache-2.0
import Testing
import Foundation
@testable import EditRunKit

/// What a recovery reads from the installer, and the previous build that only the app before versions wrote.
@Suite final class CalculatorStateTests {
    private let f: CalculatorFixture
    private let bundleID = VersionFixture.bundleID
    private var previous: URL { f.documents.appendingPathComponent("Previous") }

    init() throws { f = try CalculatorFixture() }
    deinit { f.cleanUp() }

    private func state() throws -> CalculatorInstallation.State { try f.installer.calculatorState(bundleId: bundleID) }
    private func executable(_ app: URL?) -> String? { app.flatMap { textOnDisk($0.appendingPathComponent("Calc")) } }

    @Test func nothingIsInstalledAtFirst() throws {
        let state = try state()
        #expect(!state.isInstalled && state.build == nil && state.pristine == nil && state.stepOnePrevious == nil)
    }

    @Test func anInstallNamesItsBuildItsDataAndItsUntouchedCopy() throws {
        try f.install(10)
        try f.setTape("1+1")
        // LiveContainer patches the installed copy in place, so only the untouched one can be saved.
        try Data("patched and signed".utf8).write(to: f.installedApp.appendingPathComponent("Calc"))
        let state = try state()
        #expect(state.isInstalled && state.build == 10)
        #expect(try f.tape() == "1+1")
        let untouched = try #require(executable(state.pristine))
        #expect(untouched != "patched and signed")
    }

    /// An install died between removing the old app and moving the new one in. The data is still the calculator's.
    @Test func aHalfInstalledAppIsMissingButKeepsItsDataOnTheNextInstall() throws {
        try f.install(10)
        try f.setTape("1+1")
        try FileManager.default.removeItem(at: f.installedApp)
        #expect(try !state().isInstalled)
        try f.install(11)
        #expect(try f.tape() == "1+1")
    }

    @Test func aPreviousBuildIsFoundRemovedAndGoneAfterAnUninstall() throws {
        try f.install(11)
        for remove in [f.installer.removePrevious, f.installer.uninstall] {
            try f.keepStepOnePrevious(10)
            #expect(try state().stepOnePrevious != nil)
            try remove(bundleID)
            #expect(try state().stepOnePrevious == nil)
        }
    }

    @Test func aSymlinkedPreviousBuildIsNotUsed() throws {
        try f.install(11)
        try FileManager.default.createDirectory(at: previous, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: previous.appendingPathComponent("\(bundleID).app"), withDestinationURL: f.files.makeApp(build: 12))
        #expect(try state().stepOnePrevious == nil)
    }

    @Test func theSweepRemovesWhatACrashLeftBesideThePreviousBuild() throws {
        try f.install(11)
        try f.keepStepOnePrevious(10)
        let abandoned = previous.appendingPathComponent(".\(bundleID).app.\(UUID().uuidString).tmp")
        try FileManager.default.createDirectory(at: abandoned, withIntermediateDirectories: true)
        f.installer.sweepAbandonedSnapshots()
        #expect(!isOnDisk(abandoned))
        #expect(try state().stepOnePrevious != nil)
    }
}

// SPDX-License-Identifier: Apache-2.0
@testable import AgentKit
import Testing
import Foundation
@testable import EditRunKit

/// Reasons come from the launcher, the signer, the disk and the system. The person reads all of them in plain words.
@Suite struct PlainReasonTests {
    /// What the code can produce today, as it produces it.
    static let raw = [
        "preflight: certificateMissing", "preflight: extensionMissing", "preflight: somethingNew",
        "install failed: couldNotWrite(path: \"/var/x\")", "Can't open the installed app: notFound(folder: \"a\")",
        "sign failed: lc.signer.latestCertificateInvalidErr", "sign failed: lc.signer.noCertificateFoundErr", "sign failed: zsign exited 5",
        "checkCodeSignature rejected the signature", "The app didn't show a scene.", "The previous app did not exit. Try again in a moment.",
        "stopped before it started", "The app exited before it started.", "launchFailed(\"x\")", "The operation couldn’t be completed. (EditRunKit.VersionStoreError error 2.)",
        "The previous version couldn't be put back: The operation couldn’t be completed. (EditRunKit.VersionStoreError error 2.)",
        "Error Domain=NSPOSIXErrorDomain Code=28 \"No space left on device\"",
    ]
    private static let jargon = ["The app exited", "preflight", "failed:", "lc.", "Missing", "checkCode", "scene", "exit", "Err", "operation", "error 2", "Domain", "(", "zsign", "/var"]

    private func isPlain(_ text: String) -> Bool { text.hasSuffix(".") && !Self.jargon.contains { text.contains($0) } }

    @Test(arguments: raw)
    func nothingRawIsEverShown(reason: String) throws {
        let text = try #require(PlainReason.words(for: reason))
        #expect(isPlain(text), "\(text)")
    }

    /// The pill, the Log and the host screen all take their reasons from here.
    @Test(arguments: raw)
    func norInThePillOrTheLog(reason: String) throws {
        for failure in [EditSession.Failure.couldNotSwap(reason), .couldNotStart(reason)] {
            let detail = try #require(EditStatus(phase: .failed(failure), message: nil)?.detail)
            #expect(isPlain(detail) && isPlain(EditCopy.message(for: failure)), "\(detail)")
        }
        for phase in [EditSession.Phase.restoring(after: .idle, error: reason), .finishing(error: reason)] {
            let detail = try #require(EditStatus(phase: phase, message: nil)?.detail)
            #expect(isPlain(detail), "\(detail)")
        }
    }

    @Test(arguments: ["preflight: certificateMissing", "sign failed: lc.signer.noCertificateFoundErr", "sign failed: lc.signer.latestCertificateInvalidErr",
                      "sign failed: zsign exited 5", "checkCodeSignature rejected the signature"])
    func aSigningProblemSaysWhatToDoInSettings(reason: String) throws {
        let text = try #require(PlainReason.words(for: reason))
        #expect(text.contains("certificate") && text.contains("Settings"))
    }

    @Test func aFullDiskSaysSo() throws {
        for reason in ["install failed: Error Domain=NSPOSIXErrorDomain Code=28 \"No space left on device\"",
                       "You can’t save the file “state.json” because the volume “Data” is out of space."] {
            #expect(try #require(PlainReason.words(for: reason)).contains("free space"))
        }
    }

    @MainActor @Test func whatIsAlreadyPlainIsLeftAlone() {
        for reason in ["The app crashed.", "Version 3 couldn't be opened.", "The saved copy of your calculator is damaged.",
                       "The calculator couldn't be put back yet. Tap Retry.", SwapDriver<String>.coverFailed, SwapDriver<String>.saveFailed,
                       SwapDriver<String>.keepFailed, SwapDriver<String>.journalFailed, SwapDriver<String>.notCurrent,
                       SwapDriver<String>.couldNotStart, SwapDriver<String>.endedWhileAway, SwapDriver<String>.rebuildTimedOut, RecoveryRun.didNotExit] {
            #expect(PlainReason.words(for: reason) == reason)
        }
    }

    // MARK: Builds

    private func everywhere(_ reason: String) throws -> [String] {
        let failure = EditSession.Failure.buildUnavailable(reason)
        return [try #require(PlainReason.words(for: reason)), try #require(EditStatus(phase: .failed(failure), message: nil)?.detail),
                EditCopy.message(for: failure), try #require(PlainReason.words(for: "The previous version couldn't be put back: \(reason)"))]
    }

    @Test func aBuildThatHasToWaitOrNeedsARestartSaysSo() throws {
        #expect(try #require(PlainReason.words(for: "The compiler is busy (a Lab run is in progress).")).contains("still being built"))
        for reason in ["A build is already running.", "The build was cancelled before it started.", "Packaging the app failed.",
                       "The app must be restarted before it can build again."] {
            #expect(PlainReason.words(for: reason) == reason)
        }
    }

    /// It was written for a host with a project menu, which isn't here.
    @Test func aPackageThatIsMissingSaysHowToGetIt() throws {
        let words = try #require(PackagePinsError.offline.errorDescription)
        for text in try everywhere("swift-algorithms 1.2.0 isn't downloaded on this device. Open Packages from the project menu to download it again.") {
            #expect(text.hasSuffix(words) && !text.contains("project menu") && isPlain(text), "\(text)")
        }
    }

    /// What tells the person what to do and is already plain. None of it may turn into the line for what nobody knows.
    @Test(arguments: [StoreCopy.signatureRejectedHint(nil), StoreCopy.signatureRejectedHint(.sideStore), StoreCopy.runtimeMissingHint(nil),
                      StoreCopy.runtimeMissingHint(.altStore), StoreCopy.importCertificateHint(nil), CertificateKeychain.CorruptItem().errorDescription ?? ""])
    func instructionsAreNotSwallowed(text: String) { #expect(PlainReason.words(for: text) == text) }

    @Test func whatWasBeingDoneIsKeptWhenOnlyTheErrorIsRaw() {
        #expect(PlainReason.words(for: "The previous version couldn't be put back: The operation couldn’t be completed. (X error 2.)")
            == "The previous version couldn't be put back.")
    }

    @Test func nothingToSayWhenThereIsNoReason() {
        #expect(PlainReason.words(for: nil) == nil && PlainReason.words(for: " ") == nil)
    }
}

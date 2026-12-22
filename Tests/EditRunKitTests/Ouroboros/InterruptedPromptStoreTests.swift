// SPDX-License-Identifier: Apache-2.0
import AgentKit
import Foundation
import Testing
@testable import EditRunKit

@Suite struct InterruptedPromptStoreTests {
    private let file = FileManager.default.temporaryDirectory
        .appendingPathComponent("interrupted-\(UUID().uuidString)").appendingPathComponent("interrupted-prompt.json")
    private var store: InterruptedPromptStore { InterruptedPromptStore(file: file) }
    private let photo = AttachmentRef(name: "bg.jpg", kind: .image, bytes: 4)
    private let notes = AttachmentRef(name: "notes.txt", kind: .text, bytes: 5)

    /// A calculator's `Attachments/` folder holding the named files.
    private func attachmentStore(holding names: [String]) throws -> ProjectAttachmentStore {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("attachments-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for name in names { try Data("x".utf8).write(to: directory.appendingPathComponent(name)) }
        return ProjectAttachmentStore(directory: directory)
    }

    @Test func aSavedPromptIsFoundByTheNextLaunch() throws {
        try store.save("add a tip key")
        #expect(store.load()?.prompt == "add a tip key")
    }

    @Test func nothingSavedMeansNothingToOffer() {
        #expect(store.load() == nil)
    }

    @Test func aNewerPromptReplacesTheOlderOne() throws {
        try store.save("first")
        try store.save("second")
        #expect(store.load()?.prompt == "second")
    }

    @Test func clearingForgetsIt() throws {
        try store.save("add a tip key")
        store.clear()
        #expect(store.load() == nil)
        store.clear()   // nothing there: no trouble
    }

    @Test func aDamagedFileOffersNothingAndNeverBlocks() throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: file)
        #expect(store.load() == nil)
        try store.save("works again")
        #expect(store.load()?.prompt == "works again")
    }

    @Test func aBlankPromptIsNotKept() throws {
        try store.save("   \n")
        #expect(store.load() == nil)
    }

    @Test func anOfferedPromptKeepsTheOneKnownWhenRecoveryFindsNothing() {
        let known = InterruptedRequest(prompt: "keep me", attachments: [photo])
        #expect(InterruptedPromptStore.merged(recovered: nil, known: known) == known)
        #expect(InterruptedPromptStore.merged(recovered: "newer", known: known) == InterruptedRequest(prompt: "newer", attachments: []))
        #expect(InterruptedPromptStore.merged(recovered: nil, known: nil) == nil)
    }

    @Test func recoveringTheSameRequestKeepsTheAttachmentsThatAreKnownForIt() {
        let known = InterruptedRequest(prompt: "use this photo", attachments: [photo])
        #expect(InterruptedPromptStore.merged(recovered: "use this photo", known: known) == known)
    }

    @Test func aSaveThatFailsSaysSoAndKeepsTheOlderPrompt() throws {
        struct Full: Error {}
        try store.save("first")
        let failing = InterruptedPromptStore(file: file, write: { _, _ in throw Full() })
        #expect(throws: Full.self) { try failing.save("second") }
        #expect(store.load()?.prompt == "first")
    }

    /// Complete protection refuses writes while the phone is locked, which is when a long compile's edit is interrupted.
    @Test func recoveryFilesCanBeWrittenWhileThePhoneIsLocked() {
        let options = RecoveryFile.writingOptions
        #expect(options.contains(.atomic))
        let protection = options.rawValue & Data.WritingOptions.fileProtectionMask.rawValue   // a class, not separate flags
        #expect(protection == Data.WritingOptions.completeFileProtectionUntilFirstUserAuthentication.rawValue)
    }

    // MARK: Attachments

    @Test func aSavedRequestKeepsItsAttachments() throws {
        try store.save("use this photo", attachments: [photo, notes])
        #expect(store.load() == InterruptedRequest(prompt: "use this photo", attachments: [photo, notes]))
    }

    /// 0.3 wrote only the prompt.
    @Test func aFileFromBeforeAttachmentsLoadsWithNone() throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"prompt":"add a tip key"}"#.utf8).write(to: file)
        #expect(store.load() == InterruptedRequest(prompt: "add a tip key", attachments: []))
    }

    @Test func anAttachmentWhoseFileIsGoneIsDroppedAtLoad() throws {
        try store.save("use both", attachments: [photo, notes])
        let held = try attachmentStore(holding: ["notes.txt"])
        #expect(store.load(attachmentsIn: held)?.attachments == [notes])
        #expect(store.load()?.attachments == [photo, notes])
    }

    @Test func aBlankPromptKeepsNoAttachmentsEither() throws {
        try store.save("  ", attachments: [photo])
        #expect(store.load() == nil)
    }

    // MARK: A hard kill

    /// The journal that an edit in flight leaves holds only its text, so the files are written beside it when the edit begins.
    @Test func anEditThatDiesWithoutLeavingTheAppIsOfferedWithItsAttachments() throws {
        try store.noteInFlight("use this photo", attachments: [photo])
        let recovered = InterruptedPromptStore.merged(recovered: "use this photo", known: nil, inFlight: store.inFlight())
        #expect(recovered == InterruptedRequest(prompt: "use this photo", attachments: [photo]))
    }

    @Test func anInFlightRecordForAnotherRequestIsNotUsed() throws {
        try store.noteInFlight("an older request", attachments: [photo])
        let recovered = InterruptedPromptStore.merged(recovered: "a newer one", known: nil, inFlight: store.inFlight())
        #expect(recovered == InterruptedRequest(prompt: "a newer one"))
    }

    @Test func theRecordOfTheEditInFlightGoesWhenTheRequestIsForgotten() throws {
        try store.noteInFlight("use this photo", attachments: [photo])
        store.clear()
        #expect(store.inFlight() == nil)
    }

    @Test func theInFlightRecordIsNotTheOfferedRequest() throws {
        try store.noteInFlight("use this photo", attachments: [photo])
        #expect(store.load() == nil)
    }
}

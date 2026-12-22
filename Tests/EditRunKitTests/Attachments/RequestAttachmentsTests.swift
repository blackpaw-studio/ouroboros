// SPDX-License-Identifier: Apache-2.0
import AgentKit
import Foundation
import Testing
@testable import EditRunKit

/// What the request sheet does with the files a person attaches: how many fit, and what a send commits.
@Suite struct RequestAttachmentsTests {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("request-attachments-\(UUID().uuidString)")
    private var staging: URL { root.appendingPathComponent("staging") }
    private func store(quota: Int = AttachmentLimits.projectBytes) -> ProjectAttachmentStore {
        ProjectAttachmentStore(directory: root.appendingPathComponent("Attachments"), quota: quota)
    }

    /// A text file of `bytes` bytes, staged as a picked file would be.
    private func staged(_ name: String, bytes: Int = 8) throws -> StagedAttachment {
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        let url = staging.appendingPathComponent(UUID().uuidString + ".txt")
        try Data(repeating: UInt8(ascii: "a"), count: bytes).write(to: url)
        return StagedAttachment(url: url, originalName: name, kind: .text, bytes: bytes)
    }

    private func ref(_ name: String) -> AttachmentRef { AttachmentRef(name: name, kind: .text, bytes: 8) }

    @Test func aSendCommitsTheNewFilesAfterTheOnesAlreadyAttached() throws {
        let kept = [ref("first.txt")]
        let result = try RequestAttachments.commit([staged("second.txt")], keeping: kept, in: store()).get()
        #expect(result.map(\.name) == ["first.txt", "second.txt"])
        #expect(store().find("second.txt") != nil)
    }

    @Test func aFifthAttachmentIsRefused() throws {
        let kept = ["a.txt", "b.txt", "c.txt"].map(ref)
        #expect(RequestAttachments.slotsLeft(keeping: kept, staged: 0) == 1)
        #expect(RequestAttachments.slotsLeft(keeping: kept, staged: 1) == 0)
        #expect(RequestAttachments.slotsLeft(keeping: kept, staged: 3) == 0)
        let refused = RequestAttachments.commit([try staged("d.txt"), try staged("e.txt")], keeping: kept, in: store())
        #expect(throws: RequestAttachments.Failure.tooMany) { try refused.get() }
    }

    @Test func aFullCalculatorSaysItsAttachmentSpaceIsFullAndMovesNothing() throws {
        let file = try staged("big.txt", bytes: 100)
        let result = RequestAttachments.commit([file], keeping: [], in: store(quota: 50))
        #expect(throws: RequestAttachments.Failure.spaceFull) { try result.get() }
        #expect(RequestAttachments.Failure.spaceFull.message.contains("attachment space is full"))
        // The sheet stays open on the draft: its staged copy is still there to send again.
        #expect(FileManager.default.fileExists(atPath: file.url.path))
        #expect(store().list().isEmpty)
    }

    @Test func aFileThatChangedOnDiskIsReportedAsUnreadable() throws {
        let file = try staged("gone.txt")
        try FileManager.default.removeItem(at: file.url)
        let result = RequestAttachments.commit([file], keeping: [], in: store())
        #expect(throws: RequestAttachments.Failure.unreadable) { try result.get() }
    }

    @Test func nothingNewToCommitKeepsWhatIsThere() throws {
        let kept = [ref("first.txt")]
        #expect(try RequestAttachments.commit([], keeping: kept, in: store()).get() == kept)
    }

    @Test func theSpaceIsFullOnceTheFolderPlusTheNewFilesWouldPassTheQuota() throws {
        let s = store(quota: 20)
        _ = try s.commit([staged("one.txt", bytes: 15)])
        #expect(RequestAttachments.wouldFill(s, adding: [try staged("two.txt", bytes: 6)]))
        #expect(!RequestAttachments.wouldFill(s, adding: [try staged("two.txt", bytes: 5)]))
    }
}

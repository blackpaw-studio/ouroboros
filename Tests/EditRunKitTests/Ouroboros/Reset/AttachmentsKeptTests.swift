// SPDX-License-Identifier: Apache-2.0
import AgentKit
import Foundation
import Testing
@testable import EditRunKit

/// 0.4 has no way to delete an attachment, so nothing that puts the source back may take one away: Retry and the
/// interrupted request still need them, and so does what a reset leaves behind.
@Suite struct AttachmentsKeptTests {
    private func withAttachment(_ body: (VersionFixture, ProjectAttachmentStore) throws -> Void) throws {
        let f = try VersionFixture(); defer { f.cleanUp() }
        let staging = f.root.appendingPathComponent("staging")
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        let picked = staging.appendingPathComponent("notes.txt")
        try Data("hello".utf8).write(to: picked)
        let staged = try ProjectAttachmentStore.stage(from: picked, originalName: "notes.txt", into: staging.appendingPathComponent("s")).get()
        let attachments = f.projects.attachmentStore(for: f.project.id)
        _ = try attachments.commit([staged])
        try body(f, attachments)
    }

    @Test func resettingToTheOriginalKeepsTheAttachments() throws {
        try withAttachment { f, attachments in
            try f.store.putOriginalInPlace(try f.seed("the original"))
            #expect(attachments.find("notes.txt") != nil)
        }
    }

    @Test func puttingTheSourceBackFromACheckpointKeepsTheAttachments() throws {
        try withAttachment { f, attachments in
            let id = try f.snapshots.takeNext(kind: .agent, label: "before")
            try f.setSource("changed")
            _ = try f.snapshots.restoreExactly(id: id)
            #expect(try f.source() != "changed")
            #expect(attachments.find("notes.txt") != nil)
        }
    }
}

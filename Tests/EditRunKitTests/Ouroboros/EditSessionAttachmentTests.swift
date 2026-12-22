// SPDX-License-Identifier: Apache-2.0
@testable import AgentKit
import Testing
@testable import EditRunKit

/// The attachments of a request travel with its text: into the agent, through Retry, and beside a reset.
@Suite struct EditSessionAttachmentTests {
    private typealias Event = EditSession.Event
    private let id1 = EditSession.EditID(rawValue: 1)
    private let id2 = EditSession.EditID(rawValue: 2)
    private let photo = AttachmentRef(name: "bg.jpg", kind: .image, bytes: 10)
    private let notes = AttachmentRef(name: "notes.txt", kind: .text, bytes: 20)

    private func drive(_ events: [Event], from start: EditSession = EditSession()) -> (session: EditSession, effects: [EditSession.Effect]) {
        events.reduce((start, [])) { so, event in
            let step = so.0.applying(event)
            return (step.session, so.1 + step.effects)
        }
    }

    private func interrupted(_ attachments: [AttachmentRef]) -> EditSession {
        drive([.submit("use this photo", attachments: attachments), .agentEnded(id1, .cancelled, sourceChanged: false), .restored(id1)]).session
    }

    @Test func submitHandsTheAttachmentsToTheAgent() {
        let (session, effects) = drive([.submit("use this photo", attachments: [photo, notes])])
        #expect(effects == [.begin(id1, prompt: "use this photo", attachments: [photo, notes])])
        #expect(session.attachments == [photo, notes])
    }

    @Test func aRequestWithNoAttachmentsBeginsWithNone() {
        #expect(drive([.submit("add a tip key")]).effects == [.begin(id1, prompt: "add a tip key", attachments: [])])
    }

    @Test func retryResendsTheSameAttachments() {
        let failed = drive([.submit("use this photo", attachments: [photo]), .agentEnded(id1, .turnLimit, sourceChanged: false), .restored(id1)]).session
        #expect(failed.applying(.retry).effects == [.begin(id2, prompt: "use this photo", attachments: [photo])])
    }

    @Test func anInterruptedEditOffersItsAttachments() {
        let session = interrupted([photo])
        #expect(session.offeredPrompt == "use this photo" && session.offeredAttachments == [photo])
    }

    @Test func aFailureThatIsNotOfferedAgainOffersNoAttachments() {
        let failed = drive([.submit("use this photo", attachments: [photo]), .agentEnded(id1, .turnLimit, sourceChanged: false), .restored(id1)]).session
        #expect(failed.offeredPrompt == nil && failed.offeredAttachments.isEmpty)
    }

    @Test func aResetInFrontKeepsTheWaitingRequestsAttachments() {
        let reset = interrupted([photo]).applying(.reset).session
        #expect(reset.isReset && reset.offeredPrompt == "use this photo" && reset.offeredAttachments == [photo])
        let afterReset = drive([.agentEnded(reset.editID, .succeeded(launched: false), sourceChanged: true), .swapBegan(reset.editID),
                                .swapDrawn(reset.editID), .swapProved(reset.editID), .journalCleared(reset.editID)], from: reset).session
        #expect(afterReset.offeredAttachments == [photo])
        #expect(afterReset.applying(.retry).effects == [.begin(EditSession.EditID(rawValue: 3), prompt: "use this photo", attachments: [photo])])
    }

    /// Q1: a request needs words. Attachments alone say nothing about what to change.
    @Test func submitWithOnlyAttachmentsAndNoTextIsRejected() {
        let step = EditSession().applying(.submit("  \n", attachments: [photo]))
        #expect(step.session == EditSession() && step.effects == [.rejectPrompt])
    }

    @Test func aNewRequestDoesNotInheritTheLastOnesAttachments() {
        let next = interrupted([photo]).applying(.submit("add a tip key"))
        #expect(next.effects == [.begin(id2, prompt: "add a tip key", attachments: [])] && next.session.attachments.isEmpty)
    }
}

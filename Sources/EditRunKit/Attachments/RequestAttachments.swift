// SPDX-License-Identifier: Apache-2.0
import AgentKit
import Foundation

/// What the request sheet does with the files a person attaches to an edit: how many more fit, whether the calculator's
/// attachment space can take them, and what a send commits. The files themselves are staged by the host's picker code.
public enum RequestAttachments {
    public enum Failure: Error, Equatable, Sendable {
        case tooMany, spaceFull, unreadable, other

        /// In plain words, for the sheet.
        public var message: String {
            switch self {
            case .tooMany: "Up to \(AttachmentLimits.maxPerMessage) attachments per request."
            case .spaceFull:
                "This calculator's attachment space is full (\(AssetSize.label(AttachmentLimits.projectBytes))), so nothing more can be attached."
            case .unreadable: "One of the files couldn't be read. Remove it and try again."
            case .other: "The files couldn't be attached. Try again."
            }
        }
    }

    /// How many more a request may take, counting the ones already attached and those staged to be.
    public static func slotsLeft(keeping kept: [AttachmentRef], staged: Int) -> Int {
        max(AttachmentLimits.maxPerMessage - kept.count - staged, 0)
    }

    /// Moves the staged files into the calculator's `Attachments/` and returns every attachment the request now has: `kept`
    /// (already there, from an interrupted request) and then the new ones. On a failure nothing has moved and the staged
    /// files are still where they were, so the sheet can stay open on them.
    public static func commit(_ staged: [StagedAttachment], keeping kept: [AttachmentRef],
                              in store: ProjectAttachmentStore) -> Result<[AttachmentRef], Failure> {
        guard kept.count + staged.count <= AttachmentLimits.maxPerMessage else { return .failure(.tooMany) }
        guard !staged.isEmpty else { return .success(kept) }
        do {
            return .success(kept + (try store.commit(staged)))
        } catch let reject as AttachmentReject {
            switch reject {
            case .projectFull: return .failure(.spaceFull)
            case .tooMany: return .failure(.tooMany)
            case .tooLarge, .unreadable: return .failure(.unreadable)
            default: return .failure(.other)
            }
        } catch {
            return .failure(.other)
        }
    }

    /// Adding these would pass the calculator's attachment quota, so a send would be refused.
    public static func wouldFill(_ store: ProjectAttachmentStore, adding staged: [StagedAttachment]) -> Bool {
        store.totalBytes() + staged.reduce(0, { $0 + $1.bytes }) > store.quota
    }
}

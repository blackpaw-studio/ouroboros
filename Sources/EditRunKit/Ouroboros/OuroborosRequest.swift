// SPDX-License-Identifier: Apache-2.0
import AgentKit

/// The first message of an edit. The host builds it, rather than leaving it to `AgentRunner.run(prompt:)`, so the person's
/// attachments can go in front of the text.
public enum OuroborosRequest {
    /// One user message: the attachments, then the request with the project's files, worded as the runner words it.
    public static func firstMessages(prompt: String, files: [String], attachments: [AttachmentRef],
                                     approvedDomains: [String] = [], seedLead: String = OuroborosPrompt.seedLead) -> [AgentMessage] {
        let listing = "\(seedLead)\n\n\(prompt)\n\nThe project currently contains these files:\n" + files.map { "- \($0)" }.joined(separator: "\n")
        let seed = [listing, AgentChatMessage.approvedDomainsLine(for: approvedDomains)].compactMap { $0 }.joined(separator: "\n\n")
        return [AgentMessage(role: .user, content: attachments.map(ContentBlock.attachment) + [.text(seed)])]
    }
}

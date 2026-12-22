// SPDX-License-Identifier: Apache-2.0
import AgentKit
import Foundation

/// What an edit that was interrupted was asked for: the text and the files that went with it.
public struct InterruptedRequest: Equatable, Sendable {
    public let prompt: String
    public let attachments: [AttachmentRef]
    public init(prompt: String, attachments: [AttachmentRef] = []) { self.prompt = prompt; self.attachments = attachments }
}

/// What an edit that was interrupted was asked for, kept on disk so an app that iOS kills in the background still offers
/// it (never reruns it) at the next launch. Kept until it is sent again, dismissed, emptied by the person or replaced by a
/// newly sent prompt.
///
/// The text is the person's own words, and the attachments' names are theirs too: neither is logged, and the gate record
/// doesn't take them. The files themselves stay in the calculator's `Attachments/`; only their references are kept here.
public struct InterruptedPromptStore: Sendable {
    private let file: URL
    private let write: @Sendable (Data, URL) throws -> Void

    public init(file: URL, write: @escaping @Sendable (Data, URL) throws -> Void = RecoveryFile.write) {
        self.file = file; self.write = write
    }

    /// Throws when the request couldn't be kept. The one saved before it, if any, is still there.
    public func save(_ prompt: String, attachments: [AttachmentRef] = []) throws {
        guard !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return clear() }
        try write(JSONEncoder().encode(Stored(prompt: prompt, attachments: attachments)), file)
    }

    /// With `attachmentsIn`, an attachment whose file is no longer in that folder is left out: it couldn't be sent.
    public func load(attachmentsIn folder: ProjectAttachmentStore? = nil) -> InterruptedRequest? { read(file, filter: folder) }

    private var inFlightFile: URL { file.deletingPathExtension().appendingPathExtension("in-flight.json") }

    private func read(_ source: URL, filter folder: ProjectAttachmentStore?) -> InterruptedRequest? {
        guard let stored = (try? Data(contentsOf: source)).flatMap({ try? JSONDecoder().decode(Stored.self, from: $0) }) else { return nil }
        let attachments = (stored.attachments ?? []).filter { ref in folder.map { $0.find(ref.name) != nil } ?? true }
        return InterruptedRequest(prompt: stored.prompt, attachments: attachments)
    }

    public func clear() {
        try? FileManager.default.removeItem(at: file)
        try? FileManager.default.removeItem(at: inFlightFile)
    }

    // MARK: The edit that is running

    /// Written when an edit begins, with its journal. The journal holds only the text, so a hard kill (a crash, or iOS ending
    /// the app with no background step first) would otherwise offer the text without its files. Throws when it couldn't be
    /// kept; the edit goes on, and only the files would be missing from a recovery.
    public func noteInFlight(_ prompt: String, attachments: [AttachmentRef]) throws {
        guard !attachments.isEmpty else { try? FileManager.default.removeItem(at: inFlightFile); return }
        try write(JSONEncoder().encode(Stored(prompt: prompt, attachments: attachments)), inFlightFile)
    }

    /// What `noteInFlight` last kept, for `merged`.
    public func inFlight() -> InterruptedRequest? { read(inFlightFile, filter: nil) }

    /// A recovery that finds nothing never erases a request that is already known. One that finds the text of the known
    /// request, or of the edit that was in flight, keeps what was attached to it, because the journal holds only the text.
    public static func merged(recovered: String?, known: InterruptedRequest?, inFlight: InterruptedRequest? = nil) -> InterruptedRequest? {
        guard let recovered else { return known }
        if known?.prompt == recovered { return known }
        return inFlight?.prompt == recovered ? inFlight : InterruptedRequest(prompt: recovered)
    }

    private struct Stored: Codable { let prompt: String; let attachments: [AttachmentRef]? }
}

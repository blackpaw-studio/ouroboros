// SPDX-License-Identifier: Apache-2.0
import AgentKit
import Foundation

/// The app's side of the report LiveProcess leaves in a launch's capture folder (`osw_isolation.h`).
///
/// The calculator's code can write to that folder once it is loaded. It isn't loaded before the app has replied, or before
/// the extension's window is over. The app's window starts before the extension does and is no longer, so whatever is read
/// inside it was written by the extension. A later launch has a new folder with a name nobody knows beforehand.
public struct IsolationReport: Sendable {
    public static let fileName = "isolation", replyName = "isolation-read", forcedName = "isolation-forced"
    /// No longer than `OSW_ISOLATION_WINDOW_MS`.
    public static let window: Duration = .seconds(8)
    public static let poll: Duration = .milliseconds(5)
    private static let byteLimit = 64
    /// `OSW_ISOLATION_NOT_RUN`.
    private static let notRun: Int32 = -2_147_483_647

    private let container: URL
    private let path: [String]

    /// Nil for a folder that isn't a launch's capture folder.
    public init?(captureDirectory: URL) {
        guard let location = GuestCaptureLocation.split(captureDirectory: captureDirectory) else { return nil }
        container = location.container
        path = location.path
    }

    /// The calculator process's three codes; nil when there is no whole report.
    public func read() -> IsolationCodes? {
        guard let data = ConfinedFile.read(under: container, path: path + [Self.fileName], maxBytes: Self.byteLimit) else { return nil }
        let words = String(decoding: data, as: UTF8.self).split(whereSeparator: \.isWhitespace)
        let codes = words.dropFirst(2).compactMap { Int32($0) }
        guard words.count == 5, words[0] == "isolation", words[1] == "1", codes.count == 3 else { return nil }
        let known = codes.map { $0 == Self.notRun ? nil : $0 }
        return IsolationCodes(guestSave: known[0], guestRead: known[1], marker: known[2])
    }

    /// Tells the extension that nothing more will be read, so it can load the calculator.
    @discardableResult
    public func reply() -> Bool { ConfinedFile.createEmpty(under: container, path: path + [Self.replyName]) }

    /// Waits for the report. Nil when none came inside the window, or the task was cancelled. `elapsed` is the time since
    /// before the launch, and has to count time the app was suspended.
    public func answer(within window: Duration = window, elapsed: @Sendable () async -> Duration,
                       sleep: @Sendable (Duration) async -> Void) async -> IsolationCodes? {
        while !Task.isCancelled, await elapsed() < window {
            // Judged by when it had been read, not by when the reading began: the app may have been suspended between.
            if let codes = read() { return await elapsed() < window ? codes : nil }
            await sleep(Self.poll)
        }
        return nil
    }

    /// One launch's check: the report, then the marker once more. An earlier launch's clean-up that was slow may have removed
    /// the marker before the calculator's process looked for it, and then not finding it says nothing. The second reading
    /// counts only inside the window: the calculator's code knows the marker's name, and could put it back once it is loaded.
    /// So the caller replies to the report after this, not before.
    public func check(_ placed: IsolationCodes, isProof: Bool, within window: Duration = window, elapsed: @Sendable () async -> Duration,
                      sleep: @Sendable (Duration) async -> Void, rereadMarker: @Sendable () async -> Int32?) async -> IsolationCheck {
        guard let guest = await answer(within: window, elapsed: elapsed, sleep: sleep) else { return IsolationCheck(codes: placed, isProof: isProof) }
        var codes = placed.adding(guest)
        let first = IsolationCheck(codes: codes, isProof: isProof)
        guard first.outcome != .exposed else { return first }
        let reread = await rereadMarker()
        if await elapsed() < window { codes.hostReread = reread }
        return IsolationCheck(codes: codes, isProof: isProof)
    }

    /// For a launch that ended before it drew anything and whose report hadn't come in time: the extension refused it after
    /// all. The calculator's code may have written the report by now, so only a marker that was found counts. The most it can
    /// do with that is keep itself closed.
    public func lateRefusal(_ placed: IsolationCodes, isProof: Bool) -> IsolationCheck? {
        guard let guest = read() else { return nil }
        let check = IsolationCheck(codes: placed.adding(guest), isProof: isProof)
        return check.outcome == .exposed ? check : nil
    }
}

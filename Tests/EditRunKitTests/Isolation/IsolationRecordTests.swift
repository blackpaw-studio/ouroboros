// SPDX-License-Identifier: Apache-2.0
import Foundation
import Testing
@testable import EditRunKit

@Suite struct IsolationRecordTests {
    private let log = GateLog(file: FileManager.default.temporaryDirectory.appendingPathComponent("isolation-\(UUID().uuidString)/gate.jsonl"))
    private let separate = IsolationCheck(codes: IsolationCodes(hostSave: 0, hostRead: 0, guestSave: 0, guestRead: 0, marker: -25300, hostReread: 0), isProof: true)
    private let locked = IsolationCheck(codes: IsolationCodes(hostSave: -25308, marker: nil), isProof: true)

    private func lines() throws -> [[String: AnyHashable]] {
        try String(contentsOf: log.file, encoding: .utf8).split(separator: "\n").map {
            try #require(JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: AnyHashable])
        }
    }

    @Test func theResultsFileHoldsTheOutcomeAndTheStatusCodesAndNothingElse() throws {
        log.append(separate)
        #expect(try lines() == [["kind": "isolation", "isolation": "separate", "hostSave": 0, "hostRead": 0, "guestSave": 0, "guestRead": 0, "marker": -25300, "hostReread": 0]])
    }

    @Test func aCheckThatWasNotAnsweredLeavesItsCodeOut() throws {
        log.append(locked)
        #expect(try lines() == [["kind": "isolation", "isolation": "unknown", "hostSave": -25308]])
    }

    /// The gate's verdict is about memory and time.
    @Test func itIsNotOneOfTheGatesRecords() {
        log.append(separate)
        #expect(log.records().isEmpty)
        #expect(log.summary().records == 0)
    }

    @Test func onlyAChangeIsWorthALine() {
        #expect(separate.isNews(after: nil))
        #expect(!separate.isNews(after: separate))
        #expect(locked.isNews(after: separate))
    }
}

@Suite struct IsolationCopyTests {
    /// SideStore renamed the setting. The steps have the old name, so the help has the new one.
    @Test func theHelpNamesTheSettingAsNewerVersionsOfSideStoreDo() {
        #expect(IsolationCopy.help.contains("Customize Extensions") && IsolationCopy.help.contains("Prompt User"))
    }

    /// The pill and the Log show the launcher's reason through `PlainReason`.
    @Test func theLaunchersReasonReadsAsPlainWords() {
        #expect(PlainReason.words(for: IsolationCheck.refusal) == IsolationCopy.isExposed)
    }
}

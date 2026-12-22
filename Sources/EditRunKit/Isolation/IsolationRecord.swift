// SPDX-License-Identifier: Apache-2.0
import Foundation

/// The check's line in the test results file: the outcome and the status codes, and nothing else.
private struct IsolationRecord: Encodable {
    let kind = "isolation"
    let isolation: IsolationOutcome
    let hostSave: Int32?, hostRead: Int32?, guestSave: Int32?, guestRead: Int32?, marker: Int32?, hostReread: Int32?

    init(_ check: IsolationCheck) {
        isolation = check.outcome
        hostSave = check.codes.hostSave; hostRead = check.codes.hostRead
        guestSave = check.codes.guestSave; guestRead = check.codes.guestRead
        marker = check.codes.marker; hostReread = check.codes.hostReread
    }
}

extension GateLog {
    /// Not one of the gate's records: `records()` and the summary leave it out. False when it couldn't be written.
    @discardableResult
    public func append(_ check: IsolationCheck) -> Bool { append(line: IsolationRecord(check)) }
}

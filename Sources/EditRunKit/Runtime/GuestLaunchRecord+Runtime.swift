// SPDX-License-Identifier: Apache-2.0
import Foundation
import AgentKit

/// The launch outcomes the runtime reports, kept beside the runtime types they read.
extension GuestLaunchRecord.Outcome {
    public init(_ reason: GuestSession.ExitReason) {
        switch reason {
        case .stopped: self = .stopped
        case .crashed: self = .crashed
        case .replaced: self = .replaced
        case .launchFailed: self = .launchFailed
        }
    }

    /// nil when preflight passed.
    public init?(_ preflight: LaunchPreflight.Result) {
        switch preflight {
        case .ok: return nil
        case .certificateMissing: self = .certificateMissing
        case .extensionMissing: self = .extensionMissing
        }
    }
}

extension GuestSession.ExitReason {
    /// The message that goes with the outcome, if any.
    public var detail: String? {
        switch self {
        case .crashed(let lastError): lastError
        case .launchFailed(let message): message
        case .stopped, .replaced: nil
        }
    }
}

// SPDX-License-Identifier: Apache-2.0
import Foundation

/// What first-run setup still needs, as a pure function of what is in place. The root shows the step it names and asks
/// again whenever one of the inputs changes. An installed version ends setup at once: the calculator opens even when
/// the SDK or certificate is gone, and the root says why if it can't launch.
public enum SetupGate {
    public enum FirstBuild: Equatable, Sendable {
        case idle
        case running
        case failed(String)
    }

    public enum Step: Equatable, Sendable {
        case sdk
        /// Only where the runtime signs guests with the person's own certificate.
        case certificate
        /// Can be skipped: the calculator works without a key.
        case aiKey
        /// Compile the calculator once and install it.
        case build
        /// Shows the reason and Retry.
        case buildFailed(String)
        case ready
    }

    public struct Inputs: Equatable, Sendable {
        public var hasSDK: Bool
        public var runtimeNeedsCertificate: Bool
        public var hasCertificate: Bool
        public var hasAIKey: Bool
        public var skippedAIKey: Bool
        public var hasInstalledVersion: Bool
        public var firstBuild: FirstBuild

        public init(hasSDK: Bool, runtimeNeedsCertificate: Bool, hasCertificate: Bool, hasAIKey: Bool, skippedAIKey: Bool,
                    hasInstalledVersion: Bool, firstBuild: FirstBuild) {
            self.hasSDK = hasSDK; self.runtimeNeedsCertificate = runtimeNeedsCertificate; self.hasCertificate = hasCertificate
            self.hasAIKey = hasAIKey; self.skippedAIKey = skippedAIKey; self.hasInstalledVersion = hasInstalledVersion
            self.firstBuild = firstBuild
        }
    }

    public static func step(_ inputs: Inputs) -> Step {
        if inputs.hasInstalledVersion { return .ready }
        if !inputs.hasSDK { return .sdk }
        if inputs.runtimeNeedsCertificate, !inputs.hasCertificate { return .certificate }
        if !inputs.hasAIKey, !inputs.skippedAIKey { return .aiKey }
        if case .failed(let reason) = inputs.firstBuild { return .buildFailed(reason) }
        return .build
    }
}

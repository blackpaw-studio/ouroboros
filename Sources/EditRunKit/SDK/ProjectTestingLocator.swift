// SPDX-License-Identifier: Apache-2.0
import Foundation
import AgentKit

/// The runtime of the project's own SDK (`ToolchainLayout.testing(for:projectSDK:)`); `projectSDK` reads the project's
/// SDK version from its build settings, nil when the project can't be read.
public struct ProjectTestingLocator: TestingLocating {
    let layout: ToolchainLayout
    let platform: BuildPlatform
    let projectSDK: @Sendable (UUID) async -> String?

    public init(layout: ToolchainLayout, platform: BuildPlatform, projectSDK: @escaping @Sendable (UUID) async -> String?) {
        self.layout = layout; self.platform = platform; self.projectSDK = projectSDK
    }

    public func locate(projectID: UUID) async -> TestingAvailability {
        guard let sdk = await projectSDK(projectID) else { return .missing(detail: "the project's settings couldn't be read") }
        return layout.testing(for: platform, projectSDK: sdk)
    }
}

// SPDX-License-Identifier: Apache-2.0
import Foundation
import AgentKit

/// Anthropic's key, held by `AgentSettingsModel`.
@MainActor
public struct AnthropicKeyBacking: KeyScreenBacking {
    private let settings: AgentSettingsModel
    public init(_ settings: AgentSettingsModel) { self.settings = settings }

    public var hasKey: Bool { settings.hasKey }
    public var status: RowStatus? { hasKey ? .anthropic(hasKey: true, testState: settings.testState) : nil }
    public var errorMessage: String? { settings.errorMessage }

    public var detail: String? {
        switch settings.testState {
        case .idle, .testing, .valid, .invalid: nil  // the status already says it
        case .failed(let message): message
        }
    }

    public func maskedKey() -> String? { settings.loadKey().map(KeyScreenRules.mask) }
    public func save(_ draft: String) async -> Bool { settings.saveKey(draft) }
    public func check() async { await settings.testKey(draft: "") }
    public func remove() async { settings.deleteKey() }
}

/// The optional Brave Search key, held by `AgentSettingsModel`. It has no check.
@MainActor
public struct BraveKeyBacking: KeyScreenBacking {
    private let settings: AgentSettingsModel
    public init(_ settings: AgentSettingsModel) { self.settings = settings }

    public var hasKey: Bool { settings.hasSearchKey }
    public var status: RowStatus? { hasKey ? RowStatus(text: "Saved") : nil }
    public var detail: String? { nil }
    public var errorMessage: String? { settings.searchErrorMessage }

    public func maskedKey() -> String? { settings.loadSearchKey().map(KeyScreenRules.mask) }
    public func save(_ draft: String) async -> Bool { settings.saveSearchKey(draft) }
    public func check() async {}
    public func remove() async { settings.deleteSearchKey() }
}

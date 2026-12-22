// SPDX-License-Identifier: Apache-2.0
import AgentKit
import AgentKitUI
import Foundation

/// The editor's side of AgentKitUI's chat (`AgentChatHost`): the model a new chat starts on, whether its provider has a
/// key, where Settings and "Add an API key" go, and what runs after a request (the session re-reads the last edit's
/// timing and diff). Everything comes in as closures, so it holds no UIKit and no session.
///
/// A scripted backend (the simulator E2E) needs no key: every provider counts as keyed.
@MainActor
public final class OuroborosChatHost: AgentChatHost {
    private let chosenModel: @MainActor () -> AgentModel?
    private let resolve: @MainActor (ModelRef) -> AgentModel
    private let providerHasKey: @MainActor (ModelProvider) -> Bool
    private let isScripted: Bool
    private let showSettings: @MainActor () -> Void
    private let requestKey: @MainActor (ModelProvider) -> Void
    private let didFinish: @MainActor () -> Void
    private let chat: @MainActor () -> AgentChatViewModel?

    /// - Parameters:
    ///   - chosenModel: the model Settings has chosen, key or not; nil when there is none (a custom server not set up).
    ///   - resolveModel: a thread's provider and model ID as a model (a custom server's own settings included).
    ///   - hasKey: whether a request to the provider can be sent now.
    ///   - isScripted: the backend is scripted, so no key is needed.
    ///   - openSettings: the chat points at Settings (a failed request).
    ///   - requestKey: the chat needs a key for the provider (a send without one, "Add an API key").
    ///   - didFinish: a request ended, however it ended.
    ///   - chat: the chat this is the host of, for what its last request came to.
    public init(chosenModel: @escaping @MainActor () -> AgentModel?,
                resolveModel: @escaping @MainActor (ModelRef) -> AgentModel,
                hasKey: @escaping @MainActor (ModelProvider) -> Bool,
                isScripted: Bool = false,
                openSettings: @escaping @MainActor () -> Void,
                requestKey: @escaping @MainActor (ModelProvider) -> Void,
                didFinish: @escaping @MainActor () -> Void,
                chat: @escaping @MainActor () -> AgentChatViewModel?) {
        self.chosenModel = chosenModel
        resolve = resolveModel
        providerHasKey = hasKey
        self.isScripted = isScripted
        showSettings = openSettings
        self.requestKey = requestKey
        self.didFinish = didFinish
        self.chat = chat
    }

    public var defaultModel: AgentModel? { chosenModel() }
    public func resolveModel(_ ref: ModelRef) -> AgentModel { resolve(ref) }
    public func hasKey(for ref: ModelRef) -> Bool { isScripted || providerHasKey(ref.provider) }
    public func requestAPIKey(for provider: ModelProvider) { requestKey(provider) }
    public var canOpenSettings: Bool { true }
    public func openSettings() { showSettings() }
    /// Why the last request's edit isn't on screen, when it compiled. Read from the chat, so it goes with its request: a new
    /// chat, a new request or an undo takes it away, and a relaunch brings it back.
    public var notices: [String] {
        guard let model = chat(), !model.isRunning, !model.didUndo, let last = model.chat.thread?.requests.last else { return [] }
        return ReloadFailure.notice(for: last).map { [$0] } ?? []
    }
    public func requestDidFinish(_ summary: AgentRequestSummary?) async { didFinish() }
}

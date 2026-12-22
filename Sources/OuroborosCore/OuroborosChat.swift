// SPDX-License-Identifier: Apache-2.0
import AgentKit
import AgentKitUI
import Foundation

/// The editor's chat: AgentKit's `AgentChat` with the self-editing tool policy and prompt, wrapped in AgentKitUI's
/// view model with `host` as its host. The chat streams into the model through a `DeltaSink`.
public enum OuroborosChat {
    /// The chat parts the editor shows: none. No chat list or model picker, and network approval off (the policy
    /// offers no network tool, so nothing can ask).
    public static let features: AgentChatFeatures = []

    /// The model has the editor's features from the start: a request can run before the sheet's view ever appears
    /// (the E2E, a relaunch), and the view is what would otherwise set them.
    @MainActor
    public static func makeModel(store: ProjectStore, projectID: UUID, builder: any AgentBuilding,
                                 isKnownSymbol: @escaping @Sendable (String) -> Bool,
                                 backend: @escaping @MainActor (AgentModel) -> any AgentBackend,
                                 resolveModel: @escaping @MainActor (ModelProvider, String) -> AgentModel,
                                 identity: AgentIdentity, systemPrompt: String,
                                 host: OuroborosChatHost) -> AgentChatViewModel {
        let sink = DeltaSink()
        let chat = AgentChat(store: store, projectID: projectID, builder: builder, isKnownSymbol: isKnownSymbol,
                             backend: backend, resolveModel: resolveModel, onDelta: { sink.receive?($0) },
                             identity: identity, prompt: AgentPromptConfig(system: { _, _ in systemPrompt }),
                             policy: OuroborosAgent.toolPolicy)
        let model = AgentChatViewModel(chat: chat, host: host, store: store, projectID: projectID)
        model.features = features
        sink.receive = { [weak model] delta in model?.receive(delta) }
        return model
    }
}

/// Lets the chat's streaming callback reach the view model, which doesn't exist yet when the chat is made. The chat
/// holds the sink; the sink holds the model weakly, so the model's owner alone decides how long it lives.
///
/// A copy of the relay the original host app's chat uses, rather than shared: remove it once AgentKitUI ships a
/// public relay.
@MainActor
final class DeltaSink {
    var receive: (@MainActor (AgentDelta) -> Void)?
}

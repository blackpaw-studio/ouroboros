// SPDX-License-Identifier: Apache-2.0
#if os(iOS)   // the SwiftUI layer sits on the iOS-only toolchain glue
import AgentKit
import EditRunKit
import Foundation
import Observation
import OuroborosToolchain

/// The agent's keys and model choice, as Ouroboros offers them: a key for each of AgentKit's providers (Anthropic,
/// OpenAI, DeepSeek, OpenRouter) and a custom endpoint. Keys live only in the Keychain, one item per provider, named
/// after the app's bundle ID; the model choice and the custom endpoint's settings live in UserDefaults.
@MainActor @Observable
final class AgentKeysModel {
    /// The built-in providers, in settings order. The custom endpoint has its own form.
    static let keyedProviders: [ModelProvider] = [.anthropic, .openai, .deepseek, .openrouter]

    let providers: ProvidersSettingsModel
    /// The provider a new chat uses.
    var provider: ModelProvider {
        didSet { defaults.set(provider.rawValue, forKey: Self.providerKey) }
    }
    /// The model ID a new chat uses with a built-in provider (the custom endpoint names its own).
    var modelID: String {
        didSet { defaults.set(modelID, forKey: Self.modelKey) }
    }

    @ObservationIgnored private let keyStore: @Sendable (ModelProvider) -> any AgentKeyStoring
    @ObservationIgnored private let customStore: CustomEndpointDefaults
    @ObservationIgnored let lists: ModelListStore
    @ObservationIgnored private let defaults: UserDefaults
    /// A session that never follows redirects, so a key never goes to another host.
    private static let transport = URLSessionTransport(session: URLSessionTransport.makeNonRedirectingSession())
    // UserDefaults keys and the Caches folder keep their pre-rename `selfEditing` names on purpose: installed apps keep their settings.
    private static let providerKey = "selfEditing.agentProvider"
    private static let modelKey = "selfEditing.agentModelID"

    init(bundleID: String, defaults: UserDefaults = .standard) {
        let keyStore: @Sendable (ModelProvider) -> any AgentKeyStoring = { provider in
            KeychainAPIKey(items: SecItemKeychainItems(service: "\(bundleID).agent.\(provider.rawValue)"))
        }
        let lists = ModelListStore(directory: URL.cachesDirectory.appendingPathComponent("SelfEditing/ModelLists", isDirectory: true),
                                   client: ModelListClient(transport: Self.transport))
        let customStore = CustomEndpointDefaults(key: "selfEditing.customEndpoint")
        self.keyStore = keyStore
        self.lists = lists
        self.customStore = customStore
        self.defaults = defaults
        providers = ProvidersSettingsModel(keyStore: keyStore, lists: lists, customStore: customStore)
        provider = defaults.string(forKey: Self.providerKey).flatMap(ModelProvider.init(rawValue:)) ?? .anthropic
        modelID = defaults.string(forKey: Self.modelKey) ?? ModelMetadataTable.newestOpusID
    }

    /// The model a new chat starts with; nil while its provider has no key (or no custom endpoint is set up).
    var chosenModel: (id: String, provider: ModelProvider)? {
        _ = providers.revision   // re-read when a key changes
        if provider == .custom {
            guard let custom = providers.custom else { return nil }
            return (custom.modelID, .custom)
        }
        let id = modelID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard providers.hasKey(provider), !id.isEmpty else { return nil }
        return (id, provider)
    }

    /// The model Settings has chosen, whether or not its provider has a key (the chat asks for one when it sends); nil
    /// for a custom server that isn't set up, or an empty model ID.
    var selectedModel: AgentModel? {
        _ = providers.revision
        if provider == .custom { return providers.custom?.model }
        let id = modelID.trimmingCharacters(in: .whitespacesAndNewlines)
        return id.isEmpty ? nil : ModelMetadataTable.resolve(provider: provider, id: id)
    }

    /// Whether a request to `provider` can be sent now: its key is saved, or (for the custom server) it is set up.
    func hasKey(_ provider: ModelProvider) -> Bool {
        _ = providers.revision
        return provider == .custom ? providers.custom != nil : providers.hasKey(provider)
    }

    /// The model IDs the provider's last list fetch returned (its key's Check), for the picker.
    func cachedModelIDs(_ provider: ModelProvider) -> [String] {
        _ = providers.revision
        guard let endpoint = ProviderEndpoint.builtIn(provider) else { return [] }
        return lists.cached(endpoint)?.entries.map(\.id).sorted() ?? []
    }

    /// A thread's provider and model ID as the runner's model: the custom endpoint's own settings, or AgentKit's table.
    func resolve(_ provider: ModelProvider, _ id: String) -> AgentModel {
        if provider == .custom, let custom = providers.custom, custom.modelID == id { return custom.model }
        return ModelMetadataTable.resolve(provider: provider, id: id)
    }

    /// The backend for a model. It reads only that model's provider's key, when each chat request starts.
    func backend(for model: AgentModel) -> any AgentBackend {
        let keyStore = keyStore
        do {
            return try AgentBackendFactory.make(model: model,
                                                keys: { $0 == model.provider ? (try? keyStore($0).readKey()).flatMap { $0 } : nil },
                                                custom: customStore.load(), transport: Self.transport)
        } catch {
            return FailingBackend(error: error.agentError)
        }
    }
}

/// One provider's API key as a Keychain item (`SecItemKeychainItems`: readable only while unlocked, never migrated).
struct KeychainAPIKey: AgentKeyStoring {
    let items: SecItemKeychainItems
    private static let account = "api-key"

    func readKey() throws -> String? { try items.read(account: Self.account).flatMap { String(data: $0, encoding: .utf8) } }
    func saveKey(_ key: String) throws { try items.write(account: Self.account, data: Data(key.utf8)) }
    func deleteKey() throws { try items.remove(account: Self.account) }
}

/// The custom endpoint's settings, never its key (that is a `KeychainAPIKey`). A stored value whose URL no longer
/// validates reads as no endpoint.
struct CustomEndpointDefaults: CustomEndpointStoring {
    let key: String

    func load() -> CustomEndpointConfig? { UserDefaults.standard.data(forKey: key).flatMap(CustomEndpointConfig.decode) }

    func save(_ config: CustomEndpointConfig?) {
        if let config { UserDefaults.standard.set(config.encoded(), forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }
    }
}

/// A backend that fails every turn the same way, so a model the factory couldn't serve still gets the usual error path.
struct FailingBackend: AgentBackend {
    let error: AgentError
    func turn(system: String, messages: [AgentMessage], tools: [ToolSpec],
              onDelta: @Sendable (AgentDelta) -> Void) async throws -> AgentTurn { throw error }
}

private extension AgentBackendFactory.Failure {
    /// A missing key reads as missing, not as one the provider rejected.
    var agentError: AgentError {
        switch self {
        case .missingKey: .missingKey
        case .noCustomEndpoint: .invalidResponse("No custom endpoint is set up. Add one under API keys.")
        case .invalidEndpoint: .invalidResponse("The custom endpoint's URL isn't allowed. Fix it under API keys.")
        @unknown default: .invalidResponse("The model backend couldn't be set up. Check API keys.")   // non-frozen under library evolution
        }
    }
}
#endif

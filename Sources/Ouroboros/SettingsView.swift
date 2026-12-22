// SPDX-License-Identifier: Apache-2.0
#if os(iOS)   // the SwiftUI layer sits on the iOS-only toolchain glue
import AgentKit
import EditRunKit
import OuroborosCore
import SwiftUI

/// The sheet's settings: the model and its key, the build tools (SDK and certificate) and the edits themselves.
struct SettingsView: View {
    @Environment(OuroborosSession.self) private var session
    @State private var isConfirmingRevert = false

    var body: some View {
        ScrollViewReader { proxy in
            form.task {
                guard session.scrollsSettingsToEdits else { return }
                try? await Task.sleep(for: .milliseconds(500))   // once the list has laid out
                proxy.scrollTo(Self.editsID, anchor: .top)
            }
        }
        .navigationTitle("Settings")
        .navigationBarTitleDisplayMode(.inline)
        .alert("Revert to the original app?", isPresented: $isConfirmingRevert) {
            Button("Revert", role: .destructive) { session.revert() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Every edit is undone and the app's own source comes back. Saved values stay.")
        }
        .sheet(isPresented: Bindable(session).isPullRequestPresented, onDismiss: { session.pullRequests?.reset() }) {
            PullRequestSheet().environment(session)
        }
    }

    private static let editsID = "edits"

    private var form: some View {
        Form {
            ModelSection(keys: session.keys)
            Section("API keys") {
                ForEach(AgentKeysModel.keyedProviders, id: \.self) { provider in
                    NavigationLink { KeyEntryView(keys: session.keys, provider: provider) } label: {
                        LabeledContent(provider.displayName, value: keyStatus(provider))
                    }
                }
                NavigationLink { CustomEndpointView(providers: session.keys.providers) } label: {
                    LabeledContent("Custom server", value: session.keys.providers.custom?.name ?? "Not set up")
                }
            }
            Section("Building") {
                if let sdk = session.sdk {
                    NavigationLink { SDKSetupView().environment(sdk) } label: {
                        LabeledContent("iOS SDK", value: sdkStatus(sdk))
                    }
                }
                if let certificates = session.certificates {
                    NavigationLink { CertificateView(certificates: certificates) } label: {
                        LabeledContent("Signing certificate", value: certificates.hasCertificate ? "Imported" : "None")
                    }
                }
            }
            if let pullRequests = session.pullRequests {
                Section("GitHub") {
                    NavigationLink { GitHubTokenView(model: pullRequests) } label: {
                        LabeledContent("Token", value: pullRequests.hasToken ? "Saved" : "Not set")
                    }
                }
            }
            editsSection.id(Self.editsID)
        }
    }

    private var editsSection: some View {
        Section {
            if let timing = session.lastTiming {
                LabeledContent("Last edit", value: "Edit \(timing.edit)")
                LabeledContent("Build to screen", value: Self.milliseconds(timing.totalMs))
                LabeledContent("Compile, sign, load", value: [timing.timings.compileMs, timing.timings.signMs, timing.timings.loadMs]
                    .map { $0.map(Self.milliseconds) ?? "—" }.joined(separator: " · "))
            } else {
                LabeledContent("Last edit", value: "None yet")
            }
            if session.editsOutdated {
                Label(EditHistory.outdatedMessage, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
            }
            if let diff = session.diffFile {
                ShareLink(item: diff) { Label("Share the edits as a diff", systemImage: "square.and.arrow.up") }
            }
            if session.pullRequest != nil {
                Button { session.isPullRequestPresented = true } label: {
                    Label("Open pull request", systemImage: "arrow.triangle.pull")
                }
            }
            Button(role: .destructive) { isConfirmingRevert = true } label: {
                Label("Revert to the original", systemImage: "arrow.uturn.backward")
            }
            .disabled(!session.canRevert)
        } header: {
            Text("Edits")
        } footer: {
            if session.isBuilding {
                Text("You can revert once the build finishes.")
            } else if session.chatModel?.isBusy == true {
                Text("You can revert once the agent finishes.")
            } else {
                Text("The diff runs from the source the edits began with to the last edit on screen.")
            }
        }
    }

    private func keyStatus(_ provider: ModelProvider) -> String {
        guard session.keys.providers.hasKey(provider) else { return "Not set" }
        switch session.keys.providers.status(provider) {
        case .checking: return "Checking…"
        case .invalid: return "Rejected"
        case .failed, .offline: return "Couldn't check"
        default: return "Saved"
        }
    }

    private func sdkStatus(_ sdk: SDKLibrary) -> String {
        if SDKSetupView.usesBundledSimulatorSDK(sdk) { return "Included" }
        guard let model = sdk.defaultEntry?.model else { return "Unavailable" }
        return switch model.phase {
        case .installed(let version, _): version.map { "iOS \($0)" } ?? "Included"
        case .downloading(let completed, let total, _): total > 0 ? "\(completed * 100 / total)%" : "Downloading"
        case .importing: "Importing"
        case .failed: "Needs attention"
        case .outdated: "Update needed"
        case .missing: "Not installed"
        @unknown default: "Unavailable"
        }
    }

    static func milliseconds(_ value: Double) -> String { "\(Int(value.rounded())) ms" }
}

/// The provider and model a new chat uses.
private struct ModelSection: View {
    @Bindable var keys: AgentKeysModel

    var body: some View {
        Section {
            Picker("Provider", selection: $keys.provider) {
                ForEach(AgentKeysModel.keyedProviders, id: \.self) { Text($0.displayName).tag($0) }
                if keys.providers.custom != nil { Text("Custom server").tag(ModelProvider.custom) }
            }
            if keys.provider == .custom {
                LabeledContent("Model", value: keys.providers.custom?.modelID ?? "—")
            } else {
                let listed = keys.cachedModelIDs(keys.provider)
                if listed.isEmpty {
                    TextField("Model ID", text: $keys.modelID)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } else {
                    Picker("Model", selection: $keys.modelID) {
                        if !listed.contains(keys.modelID) { Text(keys.modelID).tag(keys.modelID) }
                        ForEach(listed, id: \.self) { Text($0).tag($0) }
                    }
                }
            }
        } header: {
            Text("Model")
        } footer: {
            Text(keys.chosenModel == nil ? "Add a key for \(keys.provider.displayName) below to start."
                                         : "A new chat uses this model. A chat keeps the model it started with.")
        }
    }
}

/// One provider's key: paste, save (which checks it by fetching the model list) and delete. The key is never shown.
private struct KeyEntryView: View {
    let keys: AgentKeysModel
    let provider: ModelProvider
    @State private var draft = ""
    @State private var isSaving = false

    private var providers: ProvidersSettingsModel { keys.providers }

    var body: some View {
        Form {
            Section {
                SecureField("Paste your \(provider.displayName) API key", text: $draft)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button(providers.hasKey(provider) ? "Replace key" : "Save key") {
                    isSaving = true
                    Task {
                        if await providers.saveKey(draft, for: provider) { draft = "" }
                        isSaving = false
                    }
                }
                .disabled(draft.isEmpty || isSaving)
            } footer: {
                Text("The key stays in this iPhone's Keychain and goes only to \(provider.displayName).")
            }
            if let error = providers.keyError(provider) {
                Section { Text(error).foregroundStyle(.red) }
            }
            if providers.hasKey(provider) {
                Section {
                    LabeledContent("Status", value: statusText)
                    Button("Check again") { Task { await providers.check(provider) } }
                    Button("Delete key", role: .destructive) { Task { await providers.deleteKey(for: provider) } }
                }
            }
        }
        .navigationTitle(provider.displayName)
        .navigationBarTitleDisplayMode(.inline)
    }

    private var statusText: String {
        switch providers.status(provider) {
        case .noKey, .unchecked: "Saved"
        case .checking: "Checking…"
        case .valid(let count, _): "Works (\(count) models)"
        case .invalid: "Rejected by \(provider.displayName)"
        case .failed(let reason): "Couldn't check: \(reason)"
        case .offline(_, _, let reason): "Offline: \(reason)"
        @unknown default: "Unknown"
        }
    }
}

/// A custom server that speaks the Claude Messages or OpenAI Chat Completions format.
private struct CustomEndpointView: View {
    let providers: ProvidersSettingsModel
    @State private var draft = CustomEndpointDraft()
    @State private var errors: [CustomEndpointDraft.Field: String] = [:]
    @State private var saved = false

    var body: some View {
        Form {
            Section {
                field("Name", text: $draft.name, error: errors[.name])
                field("Base URL", text: $draft.url, error: errors[.url])
                Picker("Format", selection: $draft.format) {
                    ForEach(WireFormat.allCases, id: \.self) { Text($0.displayName).tag($0) }
                }
                SecureField(providers.keepsSavedKey(for: draft) ? "Key (leave blank to keep)" : "Key (optional)", text: $draft.key)
                    .textInputAutocapitalization(.never)
                if let error = errors[.key] { Text(error).font(.footnote).foregroundStyle(.red) }
                field("Model ID", text: $draft.modelID, error: errors[.modelID])
                field("Context window (tokens)", text: $draft.contextWindow, error: errors[.contextWindow])
            } footer: {
                Text("https anywhere, or plain http to this iPhone or your own network.")
            }
            Section {
                Button("Save") {
                    errors = providers.saveCustom(draft)
                    saved = errors.isEmpty
                }
                if providers.custom != nil {
                    Button("Remove", role: .destructive) { Task { await providers.removeCustom(); draft = CustomEndpointDraft() } }
                }
            } footer: {
                if saved { Text("Saved. Pick Custom server as the provider to use it.") }
            }
        }
        .navigationTitle("Custom server")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { if let custom = providers.custom { draft = CustomEndpointDraft(custom) } }
    }

    @ViewBuilder private func field(_ title: String, text: Binding<String>, error: String?) -> some View {
        TextField(title, text: text)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
        if let error { Text(error).font(.footnote).foregroundStyle(.red) }
    }
}
#endif

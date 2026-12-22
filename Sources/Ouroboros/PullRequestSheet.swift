// SPDX-License-Identifier: Apache-2.0
#if os(iOS)   // the SwiftUI layer sits on the iOS-only toolchain glue
import OuroborosCore
import SwiftUI
import UIKit

/// Confirms a pull request: the files, the repo and base branch, an editable title, draft or not, then Open PR. Asks for a
/// GitHub token first when there is none (or GitHub rejected the saved one), then shows progress, and finally the
/// pull request's link or what went wrong.
struct PullRequestSheet: View {
    @Environment(OuroborosSession.self) private var session
    @Environment(\.openURL) private var openURL
    @State private var title = ""

    var body: some View {
        NavigationStack {
            Group {
                if let model = session.pullRequests, let offer = session.pullRequest {
                    form(model, offer)
                } else {
                    ContentUnavailableView("No edits to send", systemImage: "arrow.triangle.pull",
                                           description: Text("Once an edit reaches the screen, it can go in a pull request."))
                }
            }
            .navigationTitle("Pull request")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbar }
        }
        .interactiveDismissDisabled(session.pullRequests?.isSending == true)
        .onAppear { if title.isEmpty { title = session.pullRequest?.suggestedTitle ?? "" } }
    }

    private func form(_ model: PullRequestModel, _ offer: PullRequestOffer) -> some View {
        Form {
            status(model)
            if !model.hasToken || model.phase.needsToken {
                GitHubTokenSection(model: model, repo: offer.repo)
            }
            Section("Title") {
                TextField("Title", text: $title, axis: .vertical)
                    .disabled(model.phase.isFinal || model.isSending)
            }
            Section {
                LabeledContent("Repository", value: offer.repo)
                LabeledContent("Base branch", value: offer.baseBranch)
                Toggle("Open as draft", isOn: Bindable(model).opensAsDraft)
                    .disabled(model.phase.isFinal || model.isSending)
            } footer: {
                Text("A \(model.opensAsDraft ? "draft " : "")pull request from a new ouroboros/ branch, starting at "
                     + "\(offer.baseBranch)'s latest commit. "
                     + "GitHub runs the repository's checks on it once.")
            }
            if let rejection = offer.rejection {
                Section { Label(rejection, systemImage: "xmark.octagon.fill").foregroundStyle(.red) }
            } else {
                Section(offer.changes.count == 1 ? "1 file" : "\(offer.changes.count) files") {
                    ForEach(offer.changes, id: \.path) { change in
                        Label {
                            Text(change.path).font(.callout.monospaced())
                        } icon: {
                            Image(systemName: change.symbol).foregroundStyle(change.tint)
                        }
                        .accessibilityLabel("\(change.path), \(change.kind)")
                    }
                }
            }
        }
    }

    @ViewBuilder private func status(_ model: PullRequestModel) -> some View {
        switch model.phase {
        case .ready:
            EmptyView()
        case .sending(let step):
            Section {
                HStack(spacing: 12) {
                    ProgressView()
                    Text(step.label)
                }
                .accessibilityElement(children: .combine)
            }
        case .opened(let opened):
            Section {
                Label("Pull request #\(opened.number) opened", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                LabeledContent("Branch", value: opened.branch)
                Button { openURL(opened.url) } label: { Label("Open on GitHub", systemImage: "safari") }
                Button { UIPasteboard.general.url = opened.url } label: { Label("Copy link", systemImage: "doc.on.doc") }
            }
        case .failed(let error):
            Section {
                Label(error.errorDescription ?? "It didn't work.", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                if case .pullRequestFailed(_, let link, _) = error {
                    Button { openURL(link) } label: { Label("Open the branch on GitHub", systemImage: "safari") }
                }
            }
        }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        let model = session.pullRequests
        ToolbarItem(placement: .cancellationAction) {
            Button(model?.phase.isFinal == true ? "Done" : "Cancel") { close() }
                .disabled(model?.isSending == true)
        }
        if let model, !model.phase.isFinal {
            ToolbarItem(placement: .confirmationAction) {
                Button("Open PR") { Task { await session.openPullRequest(title: title) } }
                    .disabled(!model.hasToken || model.isSending || session.pullRequest?.rejection != nil
                              || title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }

    private func close() {
        session.isPullRequestPresented = false
        session.pullRequests?.reset()
    }
}

/// Paste and save the GitHub token, with a link to make one. The token is never shown again once saved.
struct GitHubTokenSection: View {
    let model: PullRequestModel
    let repo: String
    @State private var draft = ""

    var body: some View {
        Section {
            SecureField("github_pat_…", text: $draft)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button(model.hasToken ? "Replace token" : "Save token") {
                if model.saveToken(draft) { draft = "" }
            }
            .disabled(draft.isEmpty)
            if let error = model.tokenError {
                Text(error).font(.footnote).foregroundStyle(.red)
            }
            Link(destination: GitHubToken.newTokenURL) {
                Label("Make a fine-grained token", systemImage: "arrow.up.right.square")
            }
        } header: {
            Text("GitHub token")
        } footer: {
            Text("Limit it to \(repo), with Contents and Pull requests set to Read and write. It stays in this iPhone's "
                 + "Keychain and goes only to GitHub.")
        }
    }
}

/// Settings → GitHub: the token, replace it or delete it.
struct GitHubTokenView: View {
    let model: PullRequestModel

    var body: some View {
        Form {
            GitHubTokenSection(model: model, repo: model.manifest.repo)
            if model.hasToken {
                Section {
                    Button("Delete token", role: .destructive) { model.deleteToken() }
                }
            }
        }
        .navigationTitle("GitHub")
        .navigationBarTitleDisplayMode(.inline)
    }
}

extension PullRequestModel.Phase {
    /// Opened: the sheet shows the link and Done. A failure keeps Open PR, which starts over on a new branch.
    var isFinal: Bool {
        if case .opened = self { true } else { false }
    }

    var needsToken: Bool {
        if case .failed(let error) = self { error.needsToken } else { false }
    }
}

private extension FileChange {
    var symbol: String {
        switch self {
        case .modified: "pencil.circle.fill"
        case .added: "plus.circle.fill"
        case .deleted: "minus.circle.fill"
        }
    }

    var tint: Color {
        switch self {
        case .modified: .orange
        case .added: .green
        case .deleted: .red
        }
    }
}
#endif

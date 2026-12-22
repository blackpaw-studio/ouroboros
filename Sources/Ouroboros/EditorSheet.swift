// SPDX-License-Identifier: Apache-2.0
#if os(iOS)   // the SwiftUI layer sits on the iOS-only toolchain glue
import AgentKit
import AgentKitUI
import OuroborosCore
import SwiftUI

/// The agent's sheet: AgentKitUI's chat, with the app's settings (keys, SDK, certificate, Revert, Share) one tap away.
///
/// The chat runs as a single thread: no chat list and no model picker (Settings chooses the model a new chat starts
/// on). Network approval is off, which denies any request for it; the self-editing tools include no network tool.
struct EditorSheet: View {
    @Environment(OuroborosSession.self) private var session
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        @Bindable var session = session
        content
            .presentationDragIndicator(.visible)
            .sheet(isPresented: $session.isSettingsPresented) {
                SettingsSheet().environment(session)
            }
    }

    @ViewBuilder private var content: some View {
        if let problem = session.problem {
            standalone {
                ContentUnavailableView("Editing is off", systemImage: "exclamationmark.triangle", description: Text(problem))
            }
        } else if let model = session.chatModel {
            AgentChatView(model: model, features: OuroborosChat.features) {
                ToolbarItem(placement: .cancellationAction) { doneButton }
                ToolbarItemGroup(placement: .primaryAction) {
                    Button { model.newChat() } label: { Label("New chat", systemImage: "square.and.pencil") }
                        .disabled(!model.canStartNewChat || model.chat.thread == nil)
                    settingsButton
                }
            } status: {
                EditStatusLine()
            }
            .agentChatTopOverlay { NoticeBanner() }
        } else {
            standalone { ProgressView("Getting ready…") }
        }
    }

    /// A state without the chat, in a navigation stack of its own so it keeps Done and Settings.
    private func standalone(@ViewBuilder _ body: () -> some View) -> some View {
        NavigationStack {
            body()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .safeAreaInset(edge: .top, spacing: 0) { NoticeBanner() }
                .navigationTitle(session.appName)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { doneButton }
                    ToolbarItem(placement: .primaryAction) { settingsButton }
                }
        }
    }

    private var doneButton: some View { Button("Done") { dismiss() } }

    private var settingsButton: some View {
        Button { session.isSettingsPresented = true } label: { Label("Settings", systemImage: "gearshape") }
    }
}

/// Settings over the chat, in a sheet with its own navigation stack (keys, SDK and certificate push inside it).
private struct SettingsSheet: View {
    @Environment(OuroborosSession.self) private var session

    var body: some View {
        NavigationStack {
            SettingsView()
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) { Button("Done") { session.isSettingsPresented = false } }
                }
        }
    }
}

/// Above the composer: the build running now, else how long the last edit took to reach the screen.
private struct EditStatusLine: View {
    @Environment(OuroborosSession.self) private var session

    var body: some View {
        Group {
            if session.isBuilding {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Building and reloading…")
                }
                .accessibilityElement(children: .combine)
            } else if let timing = session.lastTiming {
                Label("Edit \(timing.edit) on screen in \(SettingsView.milliseconds(timing.totalMs))", systemImage: "bolt.fill")
            }
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity)
    }
}

/// The session's latest notice, dismissible.
private struct NoticeBanner: View {
    @Environment(OuroborosSession.self) private var session

    var body: some View {
        if let notice = session.notice {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                Text(notice).font(.footnote).frame(maxWidth: .infinity, alignment: .leading)
                Button { session.notice = nil } label: { Image(systemName: "xmark").font(.footnote.weight(.semibold)) }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Dismiss")
            }
            .padding(12)
            .background { Rectangle().fill(.bar).overlay(Color.orange.opacity(0.12)) }
            .overlay(alignment: .bottom) { Divider() }
        }
    }
}
#endif

// SPDX-License-Identifier: Apache-2.0
#if os(iOS)   // the SwiftUI layer sits on the iOS-only toolchain glue
// The wrapper's own parameter types, so an app needs only `import Ouroboros`.
@_exported import struct OuroborosCore.EditCompileOptions
@_exported import enum OuroborosCore.EditEntry
import SwiftUI

/// Wraps an app's root view so the on-device agent can edit it while it runs:
///
/// ```swift
/// WindowGroup {
///     Ouroboros(urlScheme: "myapp") { ContentView() }
/// }
/// ```
///
/// The button and the editor sheet appear in a window of their own above the app's, so they work under any sheet the
/// app keeps up. The root must be a plain top-level view type made with no arguments (`ContentView()`): every edit compiles the
/// app's editable files into a library that makes it again. A floating button opens the agent's sheet. `urlScheme`
/// is one of the app's own URL schemes (`CFBundleURLTypes`): SideStore answers a certificate import on
/// `<urlScheme>://certificate`.
public struct Ouroboros<Content: View>: View {
    private let content: Content
    @State private var session: OuroborosSession
    @State private var overlay = OuroborosOverlay()

    /// `appName` is how the agent and the sheet name the app; it defaults to the bundle's display name.
    public init(appName: String? = nil, urlScheme: String, @ViewBuilder content: () -> Content) {
        self.init(appName: appName, urlScheme: urlScheme, entry: nil, input: (), compile: .none, content: content)
    }

    /// For an app whose root needs its launch values and its own frameworks:
    ///
    /// ```swift
    /// Ouroboros(urlScheme: "myapp", compile: EditCompileOptions(frameworks: ["API"], swiftVersion: 6),
    ///             input: launch, entry: .factory("selfEditingRoot")) { AppRoot(launch: launch) }
    /// ```
    ///
    /// Every edit calls `entry` (a top-level `func selfEditingRoot(_ input: Any) -> some View` in the editable files)
    /// with `input`, and compiles against the frameworks' interfaces in `OuroborosInterfaces/`, linking the copies
    /// in the app's `Frameworks/`.
    public init(appName: String? = nil, urlScheme: String, compile: EditCompileOptions, input: Any, entry: EditEntry,
                @ViewBuilder content: () -> Content) {
        self.init(appName: appName, urlScheme: urlScheme, entry: entry, input: input, compile: compile, content: content)
    }

    private init(appName: String?, urlScheme: String, entry: EditEntry?, input: Any, compile: EditCompileOptions,
                 content: () -> Content) {
        self.content = content()
        let name = appName ?? Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
            ?? Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "this app"
        _session = State(initialValue: OuroborosSession(rootType: Content.self, entry: entry, input: input,
                                                          compileOptions: compile, appName: name, urlScheme: urlScheme))
    }

    public var body: some View {
        root
            // The button and the editor live in a window above the app's own, so an app's persistent sheet can't cover them.
            .background(SceneReader { overlay.attach(to: $0, session: session) })
            .onOpenURL { session.certificates?.handleOpenURL($0) }
            .task { await session.start() }
    }

    /// The last good edit, or the app's compiled root until one reaches the screen. A build that is running or failed
    /// leaves this alone; each edit is a fresh view (`.id`), so its `@State` starts over.
    @ViewBuilder private var root: some View {
        if let shown = session.shown {
            shown.view
                .id(shown.number)
                .task(id: shown.number) { await session.confirmAfterAppearing(shown.number) }
        } else {
            content
        }
    }
}

/// The floating button that opens the agent's sheet. It spins while a build runs.
struct EditButton: View {
    let isBuilding: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                if isBuilding {
                    ProgressView().tint(.white)
                } else {
                    Image(systemName: "wand.and.stars")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(.white)
                }
            }
            .frame(width: 52, height: 52)
            .background(Circle().fill(Color.accentColor.gradient))
            .shadow(color: .black.opacity(0.25), radius: 8, y: 3)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isBuilding ? "Edit this app, building" : "Edit this app")
    }
}
#endif

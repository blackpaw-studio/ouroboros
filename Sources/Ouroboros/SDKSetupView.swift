// SPDX-License-Identifier: Apache-2.0
#if os(iOS)   // the SwiftUI layer sits on the iOS-only toolchain glue
import EditRunKit
import SwiftUI
import UniformTypeIdentifiers
import WebKit

/// The iOS SDK the agent builds with: get it from Apple or a Mac, watch the download, recover from a failure, or
/// re-download what's installed. A port of Ouroboros's SDK screen for the default version only (`SDKVersionView`).
struct SDKSetupView: View {
    @Environment(SDKLibrary.self) private var library
    @Environment(\.openURL) private var openURL
    @State private var isConfirmingCancel = false

    var body: some View {
        @Bindable var library = library
        Group {
            if Self.usesBundledSimulatorSDK(library) {
                Form {
                    Section {
                        LabeledContent("Version", value: "Included in this build")
                    } footer: {
                        Text("The simulator builds edits with the simulator SDK this build carries. An iPhone downloads its own.")
                    }
                }
            } else if let entry = library.defaultEntry {
                Form { sections(entry.model, version: entry.pin.sdkVersion) }
                    .alert("Cancel the download?", isPresented: $isConfirmingCancel) {
                        Button("Cancel download", role: .destructive, action: entry.model.cancel)
                        Button("Keep downloading", role: .cancel) {}
                    } message: {
                        Text("What has downloaded so far will be deleted.")
                    }
            } else {
                ContentUnavailableView("No SDK is available", systemImage: "shippingbox",
                                       description: Text("This build of the app can't download an iOS SDK."))
            }
        }
        .navigationTitle("iOS SDK")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $library.isSigningIn, onDismiss: library.cancelSignIn) {
            if let url = library.signInVersion.flatMap(library.entry)?.model.sizes?.signInURL {
                AppleSignInSheet(url: url, onSignedIn: library.signedIn)
            }
        }
        .fileImporter(isPresented: $library.isChoosingFile, allowedContentTypes: [.zip]) { result in
            library.importChosen(result.flatMap(Self.localCopy))
        }
        .alert("Couldn't Import", isPresented: Binding(get: { library.importProblem != nil },
                                                       set: { if !$0 { library.dismissImportProblem() } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(library.importProblem.map { "\($0.title). \($0.message)" } ?? "")
        }
    }

    @ViewBuilder private func sections(_ model: SDKSetupModel, version: String) -> some View {
        switch model.phase {
        case .missing: getSections(model, version: version, outdated: nil)
        case .outdated(let installed): getSections(model, version: version, outdated: installed)
        case let .downloading(completed, total, isPaused):
            Section {
                ProgressRow(title: isPaused ? "Paused" : "Downloading", completed: completed, total: total)
            } footer: {
                Text("Keep the app open while it downloads. If it stops, it continues from where it left off.")
            }
            Section {
                if isPaused {
                    Button(action: model.resume) { Label("Resume", systemImage: "play.fill") }
                } else {
                    Button(action: model.pause) { Label("Pause", systemImage: "pause.fill") }
                }
                Button(role: .destructive) { isConfirmingCancel = true } label: { Label("Cancel download", systemImage: "xmark") }
            }
        case let .importing(completed, total):
            Section {
                ProgressRow(title: "Importing", completed: completed, total: total)
            } footer: {
                Text("Every file is checked against Apple's iOS \(version) SDK.")
            }
        case .failed(let problem): failureSections(model, problem)
        case let .installed(installed, bytes):
            Section {
                LabeledContent("Version", value: installed.map { "iOS \($0)" } ?? "Included in this build")
                if bytes > 0 { LabeledContent("Size", value: Self.size(bytes)) }
            } footer: {
                Text("The agent builds your edits with this SDK. It stays on this iPhone.")
            }
            if installed != nil {
                Section {
                    Button(action: model.redownload) { Label("Re-download", systemImage: "arrow.down.circle") }
                        .disabled(model.isBuildRunning || library.isBuildRunning)
                }
            }
        @unknown default: EmptyView()
        }
    }

    @ViewBuilder private func getSections(_ model: SDKSetupModel, version: String, outdated installed: String?) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                Text("Get the iOS \(version) SDK").font(.title3.bold())
                Text("Edits are compiled on this iPhone with Apple's iOS SDK. Download it from Apple with your Apple ID; "
                     + "a free one works.")
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 4)
            if let installed {
                Label("The installed iOS \(installed) SDK doesn't match this app. Get the new one to keep editing.",
                      systemImage: "exclamationmark.triangle.fill")
            }
        }
        Section {
            LabeledContent("Download", value: Self.size(model.sizes?.download))
            LabeledContent("Free storage needed", value: Self.size(model.sizes?.freeNeeded))
        }
        Section {
            Button(action: model.startDownload) { Label("Sign in with Apple ID", systemImage: "person.crop.circle") }
        } footer: {
            Text("Only Apple's download session is read from the sign-in page, and it's kept in memory, never saved.")
        }
        Section {
            Button(action: library.chooseFile) { Label("Import from a Mac", systemImage: "laptopcomputer.and.arrow.down") }
        } footer: {
            Text("On a Mac with Xcode \(version), run make-sdk-slice.py with --zip, then choose the zip here.")
        }
    }

    @ViewBuilder private func failureSections(_ model: SDKSetupModel, _ problem: SDKProblem) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                Label(problem.title, systemImage: "exclamationmark.triangle.fill").font(.headline)
                Text(problem.message).foregroundStyle(.secondary)
            }
            .padding(.vertical, 4)
        }
        Section {
            switch problem.action {
            case .signIn: Button { model.perform(.signIn) } label: { Label("Sign in with Apple ID", systemImage: "person.crop.circle") }
            case .openAgreement(let url):
                Button { openURL(url) } label: { Label("Open the agreement", systemImage: "arrow.up.right.square") }
                Button(action: model.startDownload) { Label("Try again", systemImage: "arrow.clockwise") }
            case .retry: Button(action: model.startDownload) { Label("Try again", systemImage: "arrow.clockwise") }
            case .chooseFile: Button(action: library.chooseFile) { Label("Choose another zip", systemImage: "doc.zipper") }
            case .none: EmptyView()
            @unknown default: EmptyView()
            }
            Button(action: model.dismissFailure) { Label("Start over", systemImage: "arrow.uturn.backward") }
        }
    }

    /// On the simulator, edits build with the simulator SDK slice the bundle script copied in; the library's versions
    /// are the phone's, which the simulator never needs.
    static func usesBundledSimulatorSDK(_ library: SDKLibrary) -> Bool {
        #if targetEnvironment(simulator)
        library.isBuildAvailable
        #else
        false
        #endif
    }

    static func size(_ bytes: Int?) -> String {
        guard let bytes, bytes > 0 else { return "—" }
        return ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .decimal)
    }

    /// The picker hands back a security-scoped link; the library reads a plain local file, so it gets a copy in tmp.
    static func localCopy(_ picked: URL) -> Result<URL, any Error> {
        let scoped = picked.startAccessingSecurityScopedResource()
        defer { if scoped { picked.stopAccessingSecurityScopedResource() } }
        let copy = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString)-\(picked.lastPathComponent)")
        return Result { try FileManager.default.copyItem(at: picked, to: copy); return copy }
    }
}

private struct ProgressRow: View {
    let title: String
    let completed: Int
    let total: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline)
            ProgressView(value: Double(min(completed, max(total, 1))), total: Double(max(total, 1)))
            Text("\(SDKSetupView.size(completed)) of \(SDKSetupView.size(total))")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}

/// Apple's sign-in in a web view with a throwaway data store (a port of Ouroboros's). After sign-in Apple sets its
/// download session cookie and starts the download, which the view cancels. Only `ADCDownloadAuth` is read, handed
/// over in memory, and the store goes with the view.
private struct AppleSignInSheet: View {
    let url: URL
    let onSignedIn: (AppleDownloadCookie) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var isLoading = true

    var body: some View {
        NavigationStack {
            AppleSignInWebView(url: url, isLoading: $isLoading, onSignedIn: onSignedIn)
                .ignoresSafeArea(edges: .bottom)
                .navigationTitle("Sign in to Apple")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                    if isLoading { ToolbarItem(placement: .topBarTrailing) { ProgressView() } }
                }
        }
    }
}

private struct AppleSignInWebView: UIViewRepresentable {
    static let cookieName = "ADCDownloadAuth"
    static let downloadHost = "download.developer.apple.com"

    let url: URL
    @Binding var isLoading: Bool
    let onSignedIn: (AppleDownloadCookie) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        configuration.websiteDataStore.httpCookieStore.add(context.coordinator)
        view.load(URLRequest(url: url))
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {}

    static func dismantleUIView(_ view: WKWebView, coordinator: Coordinator) {
        view.configuration.websiteDataStore.httpCookieStore.remove(coordinator)
        view.stopLoading()
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKHTTPCookieStoreObserver {
        private let parent: AppleSignInWebView
        private var isDone = false

        init(parent: AppleSignInWebView) { self.parent = parent }

        func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse) async -> WKNavigationResponsePolicy {
            // The download itself starts once the session is set: stop it and read the session instead.
            guard navigationResponse.response.url?.host == AppleSignInWebView.downloadHost else { return .allow }
            await harvest(from: webView.configuration.websiteDataStore.httpCookieStore)
            return .cancel
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) { parent.isLoading = true }
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { parent.isLoading = false }
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) { parent.isLoading = false }

        nonisolated func cookiesDidChange(in cookieStore: WKHTTPCookieStore) {
            Task { @MainActor in await self.harvest(from: cookieStore) }
        }

        private func harvest(from store: WKHTTPCookieStore) async {
            guard !isDone else { return }
            let cookies = await store.allCookies()
            guard let match = cookies.first(where: { $0.name == AppleSignInWebView.cookieName && AppleDownloadCookie.isAppleDomain($0.domain) }),
                  let cookie = AppleDownloadCookie(name: match.name, value: match.value) else { return }
            isDone = true
            parent.onSignedIn(cookie)
        }
    }
}
#endif

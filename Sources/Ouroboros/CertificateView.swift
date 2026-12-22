// SPDX-License-Identifier: Apache-2.0
#if os(iOS)   // the SwiftUI layer sits on the iOS-only toolchain glue
import EditRunKit
import OuroborosToolchain
import SwiftUI
import UniformTypeIdentifiers

/// The certificate edits are signed with on a phone: import it from the store that installed the app (SideStore or
/// AltStore answer on `<scheme>://certificate`), or from a .p12 file.
struct CertificateView: View {
    let certificates: OuroborosCertificates
    @State private var isChoosingFile = false
    @State private var isReadingFile = false
    @State private var pickedFile: Data?
    @State private var password = ""
    @State private var fileFailure: String?

    var body: some View {
        Form {
            Section {
                LabeledContent("Certificate", value: certificates.hasCertificate ? "Imported" : "None")
                if let team = certificates.teamID { LabeledContent("Team", value: team) }
            } footer: {
                Text(Self.isSimulator ? "The simulator signs edits on its own; a certificate is only needed on an iPhone."
                                      : "Each edit is signed with the certificate of the team that installed this app.")
            }
            Section {
                ForEach(certificates.importOptions, id: \.self) { option in
                    switch option {
                    case .store(let store):
                        Button { certificates.beginImport(store) } label: {
                            Label("Import from \(store.displayName)", systemImage: "arrow.down.app")
                        }
                    case .file:
                        Button { isChoosingFile = true } label: { Label("Import a .p12 file", systemImage: "doc.badge.plus") }
                    @unknown default:
                        EmptyView()
                    }
                }
                .disabled(certificates.isImporting || isReadingFile)
                if certificates.isImporting || isReadingFile { ProgressView("Importing…") }
            } footer: {
                if let message = fileFailure ?? certificates.importMessage { Text(message) }
            }
        }
        .navigationTitle("Signing certificate")
        .navigationBarTitleDisplayMode(.inline)
        .fileImporter(isPresented: $isChoosingFile, allowedContentTypes: [.pkcs12]) { result in
            fileFailure = nil
            switch result {
            case .success(let url):
                readPicked(url)
            case .failure(let error):
                fileFailure = error.localizedDescription
            }
        }
        .alert("Certificate password", isPresented: Binding(get: { pickedFile != nil }, set: { if !$0 { pickedFile = nil } })) {
            SecureField("Password", text: $password)
            Button("Import") { importPicked() }
            Button("Cancel", role: .cancel) { pickedFile = nil; password = "" }
        } message: {
            Text("The password the .p12 file was exported with.")
        }
    }

    /// Off the main actor and size-capped: the file can be an iCloud placeholder that still has to download.
    private func readPicked(_ url: URL) {
        isReadingFile = true
        Task {
            defer { isReadingFile = false }
            do { pickedFile = try await P12FileReader.read(url) } catch { fileFailure = error.localizedDescription }
        }
    }

    private func importPicked() {
        guard let data = pickedFile else { return }
        let typed = password
        pickedFile = nil
        password = ""
        Task { fileFailure = await certificates.importFile(data, password: typed) }
    }

    private static var isSimulator: Bool {
        #if targetEnvironment(simulator)
        true
        #else
        false
        #endif
    }
}
#endif

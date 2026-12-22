// SPDX-License-Identifier: Apache-2.0
import Foundation
import Security

/// Libraries to sign, compiled once per run and copied for each test. Each one exports `answer()`, which returns 42.
enum TestLibrary: Sendable {
    /// No signature at all, so no room for one either.
    case unsigned
    /// Signed ad hoc by the linker, as the on-device linker does.
    case linkerSigned
    /// 8 MB of data signed by the linker: its page hashes alone outgrow the room the linker left.
    case large
    /// Built for an iPhone, as an edit is. macOS checks its signature but can't load it.
    case device

    /// Writes a copy into `folder`.
    func copy(to folder: URL, named name: String = "lib.dylib") throws -> URL {
        let file = folder.appendingPathComponent(name)
        try data().write(to: file)
        return file
    }

    private func data() throws -> Data {
        switch self {
        case .unsigned: try Self.unsignedData.get()
        case .linkerSigned: try Self.linkerSignedData.get()
        case .large: try Self.largeData.get()
        case .device: try Self.deviceData.get()
        }
    }

    private static let source = "int answer(void) { return 42; }\n"
    private static let unsignedData = Result { try compile(source, ["-Wl,-no_adhoc_codesign"]) }
    private static let linkerSignedData = Result { try compile(source, ["-Wl,-adhoc_codesign"]) }
    private static let largeData = Result { try compile("char padding[8 << 20] = {1};\n" + source, ["-Wl,-adhoc_codesign"]) }

    private static let deviceData = Result {
        try compile(source, ["-target", "arm64-apple-ios17.0", "-Wl,-adhoc_codesign"], sdk: "iphoneos")
    }

    private static func compile(_ source: String, _ options: [String], sdk: String = "macosx") throws -> Data {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("library-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data(source.utf8).write(to: folder.appendingPathComponent("lib.c"))
        try shell("/usr/bin/xcrun", ["--sdk", sdk, "clang", "-dynamiclib", "-o", "lib.dylib", "lib.c"] + options, in: folder)
        return try Data(contentsOf: folder.appendingPathComponent("lib.dylib"))
    }
}

/// Loads a library into this process and calls it. The kernel checks the page hashes as the pages come in.
func loadAndCall(_ library: URL) throws -> Int32 {
    guard let handle = dlopen(library.path, RTLD_NOW | RTLD_LOCAL) else {
        throw ShellError(command: "dlopen \(library.path)", output: String(cString: dlerror()))
    }
    defer { dlclose(handle) }
    guard let symbol = dlsym(handle, "answer") else { throw ShellError(command: "dlsym answer", output: "") }
    return unsafeBitCast(symbol, to: (@convention(c) () -> Int32).self)()
}

/// What the system's code signing reads back from a file.
struct CodeSignature {
    let identifier: String?
    let teamID: String?
    /// The common names of the certificates in the signature, leaf first.
    let authorities: [String]
    /// The result of the strict check, like `codesign --verify --strict`.
    let status: OSStatus

    /// Whether the signature and every page hash are right. Nothing trusts the test root, and saying so is not a fault in
    /// the signature; whether the check mentions it depends on the system.
    var isIntact: Bool { [errSecSuccess, Self.notTrusted].contains(status) }
    private static let notTrusted: OSStatus = -2_147_409_622  // CSSMERR_TP_NOT_TRUSTED

    init(of file: URL) throws {
        var created: SecStaticCode?
        guard SecStaticCodeCreateWithPath(file as CFURL, [], &created) == errSecSuccess, let code = created else {
            throw ShellError(command: "SecStaticCodeCreateWithPath", output: file.path)
        }
        status = SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckAllArchitectures), nil)
        var copied: CFDictionary?
        SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &copied)
        let info = copied as? [String: Any] ?? [:]
        identifier = info[kSecCodeInfoIdentifier as String] as? String
        teamID = info[kSecCodeInfoTeamIdentifier as String] as? String
        authorities = (info[kSecCodeInfoCertificates as String] as? [SecCertificate] ?? [])
            .compactMap { SecCertificateCopySubjectSummary($0) as String? }
    }
}

// SPDX-License-Identifier: Apache-2.0
import Foundation

/// Throwaway certificates, made with the system's openssl once per run and kept in memory: a root, and what it issued.
struct TestCertificates {
    static let teamID = "TEAM123456"
    static let password = "swordfish-7731"

    /// The p12 formats people import.
    enum Format: String, CaseIterable, Sendable {
        /// AES-256 and SHA-256, what current tools write.
        case modern
        /// RC2 and 3DES, what Keychain Access writes.
        case legacy
        /// No encryption and no MAC, what SideStore exports.
        case plain
    }

    private let p12s: [Format: Data]
    /// A certificate whose subject has no OU, so no team ID.
    let withoutTeam: Data
    /// A certificate from an issuer that is neither Apple nor in the file.
    let withoutIssuer: Data

    static func shared() throws -> TestCertificates { try cached.get() }
    private static let cached = Result { try TestCertificates() }

    func p12(_ format: Format) -> Data { p12s[format]! }

    private init() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("certificates-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        func openssl(_ arguments: [String]) throws { try shell("/usr/bin/openssl", arguments, in: folder) }
        func export(_ leaf: String, _ options: [String]) throws -> Data {
            let file = folder.appendingPathComponent("\(UUID().uuidString).p12")
            try openssl(["pkcs12", "-export", "-inkey", "leaf.key", "-in", "\(leaf).pem", "-out", file.path] + options)
            return try Data(contentsOf: file)
        }
        func issue(_ leaf: String, subject: String) throws {
            try openssl(["req", "-new", "-key", "leaf.key", "-subj", subject, "-out", "\(leaf).csr"])
            try openssl(["x509", "-req", "-in", "\(leaf).csr", "-CA", "root.pem", "-CAkey", "root.key", "-CAcreateserial",
                         "-days", "2", "-extfile", "leaf.ext", "-out", "\(leaf).pem"])
        }

        try Data("keyUsage=critical,digitalSignature\nextendedKeyUsage=critical,codeSigning\n".utf8)
            .write(to: folder.appendingPathComponent("leaf.ext"))
        try openssl(["req", "-x509", "-newkey", "rsa:2048", "-nodes", "-keyout", "root.key", "-out", "root.pem", "-days", "2",
                     "-subj", "/CN=Ouroboros Test Root"])
        try openssl(["genrsa", "-out", "leaf.key", "2048"])
        try issue("leaf", subject: "/CN=Test Development/OU=\(Self.teamID)/O=Test")
        try issue("no-team", subject: "/CN=Test Development/O=Test")

        let root = ["-certfile", "root.pem"], locked = ["-passout", "pass:\(Self.password)"]
        let modern = locked + ["-keypbe", "AES-256-CBC", "-certpbe", "AES-256-CBC", "-macalg", "sha256"]
        let legacy = locked + ["-keypbe", "PBE-SHA1-3DES", "-certpbe", "PBE-SHA1-RC2-40", "-macalg", "sha1"]
        let plain = ["-passout", "pass:", "-keypbe", "NONE", "-certpbe", "NONE", "-nomac"]
        p12s = [
            .modern: try export("leaf", root + modern),
            .legacy: try export("leaf", root + legacy),
            .plain: try export("leaf", root + plain),
        ]
        withoutTeam = try export("no-team", root + modern)
        withoutIssuer = try export("leaf", modern)
    }
}

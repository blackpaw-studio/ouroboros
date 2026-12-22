// SPDX-License-Identifier: Apache-2.0
import CryptoKit
import Foundation
import Security

/// The code signature inside a thin 64-bit Mach-O, read byte by byte, for what macOS's own checker doesn't say: which blobs
/// it has, and what is in every code directory instead of only the best one.
struct SignatureBlobs {
    enum HashType: UInt8 { case sha1 = 1, sha256 = 2 }

    /// The slots as the kernel numbers them (`cs_blobs.h`).
    enum Slot {
        static let codeDirectory: UInt32 = 0, entitlements: UInt32 = 5, derEntitlements: UInt32 = 7
        static let alternateCodeDirectory: UInt32 = 0x1000, cms: UInt32 = 0x10000
    }

    struct CodeDirectory {
        let bytes: Data
        let hashType: HashType?
        let identifier: String
        let teamID: String?
        /// Whether every page of the file still has the hash recorded for it.
        let pagesMatch: Bool
        /// The hashes recorded for the blobs beside it, by slot; a slot that has none is all zeros or missing.
        let specialHashes: [UInt32: Data]
    }

    let blobs: [UInt32: Data]
    let codeDirectories: [CodeDirectory]

    /// The certificate signature, as Security's CMS decoder reads it over the first code directory; nil without one.
    let certificateSignature: CertificateSignature?

    /// Whether every page, every blob beside the code directories, and the certificate signature are as signed.
    var isIntact: Bool {
        certificateSignature?.isValid == true && certificateSignature?.directoryHashes == directoryHashes
            && codeDirectories.allSatisfy { directory in
            directory.pagesMatch && blobs.allSatisfy { slot, blob in
                slot == Slot.codeDirectory || slot >= Slot.alternateCodeDirectory
                    || directory.hashType?.hash(blob) == directory.specialHashes[slot]
            }
        }
    }

    /// What the certificate signature has to say about the code directories. Its content is only the first one, so these
    /// hashes are all that ties it to the others.
    var directoryHashes: CertificateSignature.DirectoryHashes {
        let hashes = codeDirectories.compactMap { directory in directory.hashType.map { ($0, $0.hash(directory.bytes)) } }
        let shortLength = 20
        return .init(short: hashes.map { $0.1.prefix(shortLength) }, full: hashes.map { .init(type: $0.0, hash: $0.1) })
    }

    init(of file: URL) throws {
        let image = try Data(contentsOf: file)
        guard let start = Self.signatureOffset(in: image) else {
            throw ShellError(command: "read signature", output: "\(file.lastPathComponent) has none")
        }
        let signature = Data(image[start...])
        blobs = (0..<Int(signature.big(8))).reduce(into: [:]) { found, index in
            let offset = Int(signature.big(16 + 8 * index))
            found[signature.big(12 + 8 * index)] = signature.subdata(in: offset..<offset + Int(signature.big(offset + 4)))
        }
        codeDirectories = [Slot.codeDirectory, Slot.alternateCodeDirectory].compactMap { [blobs] in blobs[$0] }
            .map { CodeDirectory($0, image: image) }
        let blobHeader = 8
        certificateSignature = try blobs[Slot.cms].flatMap { [codeDirectories] cms in
            try codeDirectories.first.map { try CertificateSignature(Data(cms.dropFirst(blobHeader)), over: $0.bytes) }
        }
    }

    private static func signatureOffset(in image: Data) -> Int? {
        let codeSignatureCommand: UInt32 = 0x1d, headerSize = 32
        var command = headerSize
        for _ in 0..<image.little(16) {
            if image.little(command) == codeSignatureCommand { return Int(image.little(command + 8)) }
            command += Int(image.little(command + 4))
        }
        return nil
    }
}

extension SignatureBlobs.CodeDirectory {
    fileprivate init(_ bytes: Data, image: Data) {
        let type = SignatureBlobs.HashType(rawValue: bytes[37]), hashSize = Int(bytes[36]), pageSize = 1 << Int(bytes[39])
        let hashes = Int(bytes.big(16)), codeLimit = Int(bytes.big(32)), team = Int(bytes.big(48))
        func recorded(_ slot: Int) -> Data { bytes.subdata(in: hashes + slot * hashSize..<hashes + (slot + 1) * hashSize) }
        func text(at offset: Int) -> String { String(decoding: bytes[offset...].prefix { $0 != 0 }, as: UTF8.self) }

        self.bytes = bytes
        hashType = type
        identifier = text(at: Int(bytes.big(20)))
        teamID = team == 0 ? nil : text(at: team)
        let pages = stride(from: 0, to: codeLimit, by: pageSize).map { image[$0..<min($0 + pageSize, codeLimit)] }
        pagesMatch = pages.count == Int(bytes.big(28))
            && pages.enumerated().allSatisfy { type?.hash($0.element) == recorded($0.offset) }
        specialHashes = Dictionary(uniqueKeysWithValues: (0..<Int(bytes.big(24))).map { (UInt32($0 + 1), recorded(-$0 - 1)) })
    }
}

struct CertificateSignature {
    /// The signed attributes that name the code directories, in the order they are written.
    struct DirectoryHashes: Equatable {
        struct Entry: Equatable {
            let type: SignatureBlobs.HashType?
            let hash: Data
        }

        /// 1.2.840.113635.100.9.1: a property list with the first 20 bytes of each hash.
        let short: [Data]
        /// 1.2.840.113635.100.9.2: each whole hash with its algorithm.
        let full: [Entry]
    }

    /// The signature is right for the signed bytes. Whether anything trusts the certificate is not asked.
    let isValid: Bool
    /// The common names of the certificates in it.
    let authorities: Set<String>
    let directoryHashes: DirectoryHashes

    init(_ cms: Data, over content: Data) throws {
        directoryHashes = try DirectoryHashes(cms)
        var created: CMSDecoder?
        CMSDecoderCreate(&created)
        guard let decoder = created,
              cms.withUnsafeBytes({ CMSDecoderUpdateMessage(decoder, $0.baseAddress!, $0.count) }) == errSecSuccess,
              CMSDecoderSetDetachedContent(decoder, content as CFData) == errSecSuccess,
              CMSDecoderFinalizeMessage(decoder) == errSecSuccess else {
            throw ShellError(command: "CMSDecoder", output: "the certificate signature can't be read")
        }
        var status = CMSSignerStatus.unsigned, certificates: CFArray?
        CMSDecoderCopySignerStatus(decoder, 0, SecPolicyCreateBasicX509(), false, &status, nil, nil)
        CMSDecoderCopyAllCerts(decoder, &certificates)
        isValid = status == .valid
        authorities = Set((certificates as? [SecCertificate] ?? []).compactMap { SecCertificateCopySubjectSummary($0) as String? })
    }
}

extension CertificateSignature.DirectoryHashes {
    private static let shortID = Data([0x06, 0x09, 0x2a, 0x86, 0x48, 0x86, 0xf7, 0x63, 0x64, 0x09, 0x01])
    private static let fullID = Data([0x06, 0x09, 0x2a, 0x86, 0x48, 0x86, 0xf7, 0x63, 0x64, 0x09, 0x02])

    fileprivate init(_ cms: Data) throws {
        /// The values of the attribute: the set after its identifier.
        func values(of attribute: Data) -> [DERElement] {
            cms.range(of: attribute).flatMap { DERElement.all(in: cms[$0.upperBound...]).first }?.children ?? []
        }
        short = try values(of: Self.shortID).flatMap { value in
            let list = try PropertyListSerialization.propertyList(from: value.content, format: nil) as? [String: [Data]]
            return list?["cdhashes"] ?? []
        }
        full = values(of: Self.fullID).compactMap { value in
            let parts = value.children
            return parts.count == 2 ? Entry(type: .init(algorithm: parts[0].content), hash: parts[1].content) : nil
        }
    }
}

/// One element of a DER encoding with a one-byte tag, which is all a signature's attributes use.
private struct DERElement {
    let content: Data
    var children: [DERElement] { Self.all(in: content) }

    /// The elements one after another in `data`, up to the first that doesn't fit.
    static func all(in data: Data) -> [DERElement] {
        var rest = data, found: [DERElement] = []
        while rest.count >= 2 {
            let bytes = Data(rest), first = Int(bytes[1])
            let lengthSize = first < 0x80 ? 0 : first & 0x7f, header = 2 + lengthSize
            guard bytes.count >= header else { break }
            let length = lengthSize == 0 ? first : bytes[2..<header].reduce(0) { $0 << 8 | Int($1) }
            guard bytes.count >= header + length else { break }
            found.append(DERElement(content: Data(bytes[header..<header + length])))
            rest = bytes[(header + length)...]
        }
        return found
    }
}

extension SignatureBlobs.HashType {
    /// From an algorithm's object identifier, as DER has it.
    fileprivate init?(algorithm: Data) {
        switch algorithm {
        case Data([0x2b, 0x0e, 0x03, 0x02, 0x1a]): self = .sha1
        case Data([0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x02, 0x01]): self = .sha256
        default: return nil
        }
    }

    func hash(_ data: Data) -> Data {
        switch self {
        case .sha1: Data(Insecure.SHA1.hash(data: data))
        case .sha256: Data(SHA256.hash(data: data))
        }
    }
}

private extension Data {
    func big(_ offset: Int) -> UInt32 { self[startIndex + offset..<startIndex + offset + 4].reduce(0) { $0 << 8 | UInt32($1) } }
    func little(_ offset: Int) -> UInt32 { big(offset).byteSwapped }
}

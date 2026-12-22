// SPDX-License-Identifier: Apache-2.0
import AgentKit
import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import EditRunKit

/// Pictures from Photos are stored smaller than the originals, so a calculator's 50 MB doesn't fill after a few photos.
@Suite struct PhotoDownscalerTests {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("downscale-\(UUID().uuidString)")

    /// A solid picture of the given size, written as `type` (JPEG or PNG).
    private func picture(width: Int, height: Int, name: String, type: UTType = .jpeg) throws -> StagedAttachment {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(CGColor(red: 0.9, green: 0.2, blue: 0.1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let url = folder.appendingPathComponent(UUID().uuidString + (type == .png ? ".png" : ".jpg"))
        let destination = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        #expect(CGImageDestinationFinalize(destination))
        let bytes = (try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
        return StagedAttachment(url: url, originalName: name, kind: .image, bytes: bytes)
    }

    private func size(of url: URL) -> (width: Int, height: Int)? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return (w, h)
    }

    @Test func aLargePictureIsScaledToTheLongSideLimitKeepingItsShape() throws {
        let original = try picture(width: 4000, height: 3000, name: "Photo-1.jpg")
        let smaller = PhotoDownscaler.downscaled(original)
        let dimensions = try #require(size(of: smaller.url))
        #expect(max(dimensions.width, dimensions.height) == PhotoDownscaler.maxLongSide)
        #expect(abs(Double(dimensions.width) / Double(dimensions.height) - 4.0 / 3.0) < 0.01)
        let onDisk = try FileManager.default.attributesOfItem(atPath: smaller.url.path)[.size] as? Int
        #expect(smaller.kind == .image && smaller.bytes == onDisk)
    }

    @Test func theOriginalIsDeletedOnceItsSmallerCopyIsWritten() throws {
        let original = try picture(width: 3000, height: 1000, name: "Photo-1.jpg")
        let smaller = PhotoDownscaler.downscaled(original)
        #expect(smaller.url != original.url)
        #expect(!FileManager.default.fileExists(atPath: original.url.path))
        #expect(FileManager.default.fileExists(atPath: smaller.url.path))
    }

    @Test func aPictureThatAlreadyFitsIsLeftAlone() throws {
        let original = try picture(width: 1600, height: 900, name: "Photo-1.jpg")
        #expect(PhotoDownscaler.downscaled(original) == original)
        #expect(FileManager.default.fileExists(atPath: original.url.path))
    }

    @Test func aLargePictureOfAnotherTypeComesOutAsAJPEGUnderTheSameBaseName() throws {
        let original = try picture(width: 3000, height: 2500, name: "Photo-2.png", type: .png)
        let smaller = PhotoDownscaler.downscaled(original)
        #expect(smaller.originalName == "Photo-2.jpg" && smaller.url.pathExtension == "jpg")
    }

    @Test func whatCantBeDecodedIsKeptAsItIs() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("odd.jpg")
        try Data("not an image".utf8).write(to: url)
        let original = StagedAttachment(url: url, originalName: "Photo-3.jpg", kind: .image, bytes: 12)
        #expect(PhotoDownscaler.downscaled(original) == original)
    }

    @Test func aLimitOfItsOwnIsUsed() throws {
        let original = try picture(width: 1000, height: 500, name: "Photo-4.jpg")
        let dimensions = try #require(size(of: PhotoDownscaler.downscaled(original, maxLongSide: 400).url))
        #expect(max(dimensions.width, dimensions.height) == 400)
    }

    // MARK: Whatever the source: Photos, Files, the pasteboard

    @Test func aLargePictureFromFilesIsScaledLikeOneFromPhotos() throws {
        let picked = try picture(width: 4000, height: 3000, name: "diagram.png", type: .png)
        guard case .success(let stored) = PhotoDownscaler.shrunk(.success(picked), to: 2048) else { Issue.record("not staged"); return }
        let dimensions = try #require(size(of: stored.url))
        #expect(max(dimensions.width, dimensions.height) == 2048 && stored.originalName == "diagram.jpg")
    }

    @Test func aTextFileIsNotTouched() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("notes.txt")
        try Data("a note".utf8).write(to: url)
        let file = StagedAttachment(url: url, originalName: "notes.txt", kind: .text, bytes: 6)
        #expect(PhotoDownscaler.shrunk(.success(file), to: 2048) == .success(file))
    }

    @Test func aRefusedFileStaysRefused() {
        #expect(PhotoDownscaler.shrunk(.failure(.unreadable), to: 2048) == .failure(.unreadable))
    }

    @Test func withoutALimitNothingIsScaled() throws {
        let picked = try picture(width: 4000, height: 3000, name: "Photo-1.jpg")
        #expect(PhotoDownscaler.shrunk(.success(picked), to: nil) == .success(picked))
    }
}

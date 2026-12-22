// SPDX-License-Identifier: Apache-2.0
import AgentKit
import CoreGraphics
import Foundation
import ImageIO

/// Pictures can be many megabytes, whether they come from Photos, Files or the pasteboard, and a calculator's attachments have
/// no way to be deleted, so they would use up its 50 MB after a dozen. This stores them with a long side of at most `maxLongSide`, as JPEG, which is far more than the
/// AI is shown (`ImageFit` takes it down to 1568) and enough for a background.
public enum PhotoDownscaler {
    public static let maxLongSide = 2048
    private static let quality = 0.85

    /// What staging made of a file, with a picture scaled to `limit` (nil: as it was). Anything that isn't a picture too large
    /// for it, or was refused, comes back as it was.
    public static func shrunk(_ staged: Result<StagedAttachment, AttachmentReject>, to limit: Int?) -> Result<StagedAttachment, AttachmentReject> {
        guard let limit, case .success(let file) = staged, file.kind == .image else { return staged }
        return .success(downscaled(file, maxLongSide: limit))
    }

    /// A staged picture scaled to fit `maxLongSide`, in a new file beside the original, which goes. A picture that already
    /// fits, or one that can't be decoded, is returned as it was.
    public static func downscaled(_ staged: StagedAttachment, maxLongSide: Int = maxLongSide) -> StagedAttachment {
        let noCache = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(staged.url as CFURL, noCache), CGImageSourceGetCount(source) > 0,
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Int, let height = props[kCGImagePropertyPixelHeight] as? Int,
              max(width, height) > maxLongSide else { return staged }
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                       kCGImageSourceThumbnailMaxPixelSize: maxLongSide] as CFDictionary
        guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options), let flat = onWhite(thumbnail) else { return staged }

        let target = staged.url.deletingLastPathComponent().appendingPathComponent("\(UUID().uuidString).jpg")
        guard let destination = CGImageDestinationCreateWithURL(target as CFURL, "public.jpeg" as CFString, 1, nil) else { return staged }
        CGImageDestinationAddImage(destination, flat, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(destination),
              let bytes = (try? FileManager.default.attributesOfItem(atPath: target.path))?[.size] as? Int else {
            try? FileManager.default.removeItem(at: target)
            return staged
        }
        try? FileManager.default.removeItem(at: staged.url)
        let base = (staged.originalName as NSString).deletingPathExtension
        return StagedAttachment(url: target, originalName: "\(base).jpg", kind: .image, bytes: bytes)
    }

    /// JPEG has no alpha: a transparent picture would come out black.
    private static func onWhite(_ image: CGImage) -> CGImage? {
        guard let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        let frame = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(frame)
        context.draw(image, in: frame)
        return context.makeImage()
    }
}

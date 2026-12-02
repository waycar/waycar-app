import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// A decoded preview, downsampled through ImageIO so a full-size image never
/// sits in memory. `@unchecked`: a `CGImage` is immutable.
struct ImageThumbnail: @unchecked Sendable {
    let image: CGImage

    /// The raster formats both thumbnails and terminal file previews allow.
    /// Match exactly: image conformance would admit unintended decoders.
    static let allowedTypes: Set<UTType> = [.png, .jpeg, .gif, .heic, .heif, .webP]

    typealias Decoder = @Sendable (CGImageSource, CFDictionary) -> CGImage?

    /// Decodes `data` off the main actor at most `maxPixelSize` on its long
    /// side, orientation applied. Nil when its detected type is not allowed,
    /// it is not decodable, or it fails `ImageSourceBounds` (per-side and
    /// `ImagePreparer.maximumSourcePixelCount` limits).
    static func make(
        data: Data, maxPixelSize: Int, decode: @escaping Decoder = decodeImage
    ) async -> ImageThumbnail? {
        await Task.detached(priority: .userInitiated) { () -> ImageThumbnail? in
            guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions) else { return nil }
            return downsampled(source, maxPixelSize: maxPixelSize, claimedTypes: [], decode: decode)
        }.value
    }

    /// Decodes the file at `url`; its extension and any claimed MIME type
    /// must agree with the detected type. Neither is used as a decoder hint.
    static func make(
        contentsOf url: URL, maxPixelSize: Int, claimedType: UTType? = nil,
        decode: @escaping Decoder = decodeImage
    ) async -> ImageThumbnail? {
        await Task.detached(priority: .userInitiated) { () -> ImageThumbnail? in
            var claimedTypes = claimedType.map { [$0] } ?? []
            if !url.pathExtension.isEmpty {
                guard let type = UTType(filenameExtension: url.pathExtension) else { return nil }
                claimedTypes.append(type)
            }
            guard claimedTypes.allSatisfy(allowedTypes.contains),
                // Read bytes, not a URL: the filename cannot select a decoder.
                let data = try? Data(contentsOf: url, options: .mappedIfSafe),
                let source = CGImageSourceCreateWithData(data as CFData, sourceOptions)
            else { return nil }
            return downsampled(source, maxPixelSize: maxPixelSize, claimedTypes: claimedTypes, decode: decode)
        }.value
    }

    private static var sourceOptions: CFDictionary {
        // No kCGImageSourceTypeIdentifierHint: identify only from the bytes.
        [kCGImageSourceShouldCache: false] as CFDictionary
    }

    private static func downsampled(
        _ source: CGImageSource, maxPixelSize: Int, claimedTypes: [UTType], decode: Decoder
    ) -> ImageThumbnail? {
        // Check before reading image properties or decoding any pixels.
        guard let identifier = CGImageSourceGetType(source) as String?,
            let type = UTType(identifier), allowedTypes.contains(type),
            claimedTypes.allSatisfy({ matches(type, claim: $0) }),
            ImageSourceBounds.boundedDimensions(
                of: source, maximumPixelCount: ImagePreparer.maximumSourcePixelCount) != nil
        else { return nil }
        let thumbnailOptions = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ] as CFDictionary
        guard let image = decode(source, thumbnailOptions) else { return nil }
        return ImageThumbnail(image: image)
    }

    private static func matches(_ type: UTType, claim: UTType) -> Bool {
        // A HEVC image in a .heif container is identified as HEIC by ImageIO.
        type == claim || ((type == .heic || type == .heif) && (claim == .heic || claim == .heif))
    }

    static func decodeImage(_ source: CGImageSource, options: CFDictionary) -> CGImage? {
        CGImageSourceCreateThumbnailAtIndex(source, 0, options)
    }
}

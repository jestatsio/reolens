import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Longest side of a snapshot sent to an MCP client, unless it asks for full
/// size. A 4K still is several times larger than a model needs to read it.
let snapshotMaxPixels = 1920

/// A JPEG whose longest side is `maxPixels`, or nil when `data` is already that
/// small or isn't a readable image.
func downscaledJPEG(_ data: Data, maxPixels: Int) -> Data? {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
          let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
          let width = properties[kCGImagePropertyPixelWidth] as? Int,
          let height = properties[kCGImagePropertyPixelHeight] as? Int,
          max(width, height) > maxPixels,
          let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
              kCGImageSourceCreateThumbnailFromImageAlways: true,
              kCGImageSourceCreateThumbnailWithTransform: true,
              kCGImageSourceThumbnailMaxPixelSize: maxPixels,
          ] as CFDictionary) else { return nil }
    return jpegData(image)
}

func jpegData(_ image: CGImage) -> Data? {
    let output = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
    CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
    return CGImageDestinationFinalize(destination) ? output as Data : nil
}

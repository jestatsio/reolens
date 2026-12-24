#if canImport(AppKit)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

// MARK: - Cross-platform image bridge

#if canImport(AppKit)
public typealias PlatformImage = NSImage
public extension NSImage {
    func jpegData(quality: CGFloat) -> Data? {
        guard let tiff = self.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff) else { return nil }
        return rep.representation(using: .jpeg, properties: [.compressionFactor: quality])
    }
}
#elseif canImport(UIKit)
public typealias PlatformImage = UIImage
public extension UIImage {
    func jpegData(quality: CGFloat) -> Data? {
        self.jpegData(compressionQuality: quality)
    }
}
#endif

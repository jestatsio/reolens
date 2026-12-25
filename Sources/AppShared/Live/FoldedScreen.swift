import SwiftUI

/// The two halves of a view that lies across the bend of a folded iPhone. Video goes on the
/// first, controls on the second.
///
/// Platform difference: only an iPhone folds. Everywhere else, and before iOS 27.1, there is
/// never one. It comes from the area that the system reserves for the bend and not from the
/// angle, which Apple advises against for layout. That area is the same at every angle, so
/// nothing moves with the hand.
struct FoldedScreen: Equatable {
    /// Without the strip at the bend.
    let video: CGRect, controls: CGRect
    /// Side by side, because it is held like a book. Otherwise it stands on a table.
    let isBook: Bool

    /// The width of the strip.
    var gap: CGFloat { isBook ? controls.minX - video.maxX : controls.minY - video.maxY }

    /// Nil when there is nothing on one side of the bend.
    init?(bend: CGRect, in size: CGSize) {
        let space = CGRect(origin: .zero, size: size), bend = bend.intersection(space)
        guard !bend.isNull, !bend.isEmpty else { return nil }
        isBook = bend.height > bend.width
        if isBook {
            video = CGRect(x: 0, y: 0, width: bend.minX, height: size.height)
            controls = CGRect(x: bend.maxX, y: 0, width: size.width - bend.maxX, height: size.height)
        } else {
            video = CGRect(x: 0, y: 0, width: size.width, height: bend.minY)
            controls = CGRect(x: 0, y: bend.maxY, width: size.width, height: size.height - bend.maxY)
        }
        guard !video.isEmpty, !controls.isEmpty else { return nil }
    }
}

extension GeometryProxy {
    /// Nil for a flat or closed screen.
    var foldedScreen: FoldedScreen? {
        guard #available(iOS 27.1, macOS 27.1, *) else { return nil }
        return reservedRegions(kind: .division).first.flatMap { FoldedScreen(bend: $0.frame, in: size) }
    }
}

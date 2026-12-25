import SwiftUI

/// Reolens's own Liquid Glass, in one place.
///
/// Glass is for what floats above content: controls and badges on video, and short
/// messages. The system draws it for toolbars, sidebars, tabs, menus and sheets.
/// Lists, rows and settings are plain, and glass never sits on glass.
public enum ReolensGlass {
    /// The corners of every picture and video in a grid.
    static let pictureRadius: CGFloat = 12
}

public extension View {

    /// Apply Liquid Glass to a small toast / HUD — the snapshot-
    /// saved confirmation, retry hint, etc.
    func reolensGlassToast() -> some View {
        self
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .glassEffect(.regular, in: .capsule)
    }

    /// The background of a camera control: clear glass over the video, with a dark
    /// layer so that white symbols read on a bright picture. A plain fill below it.
    @ViewBuilder
    func reolensCameraControl(isOverVideo: Bool, in shape: some Shape) -> some View {
        if isOverVideo {
            glassEffect(.clear, in: shape)
                .background(.black.opacity(0.6), in: shape)
        } else {
            background(.quaternary, in: shape)
        }
    }
}

extension View {
    /// Small text on a picture: white on a dark shape, so that it reads on any.
    func onPicture() -> some View {
        font(.caption.weight(.medium).monospacedDigit())
            .foregroundStyle(.white)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(.black.opacity(0.65), in: .capsule)
    }
}

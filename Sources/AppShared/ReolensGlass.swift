import SwiftUI

/// Reolens's own Liquid Glass, in one place.
///
/// Glass is for what floats above content: controls and badges on video, and short
/// messages. The system draws it for toolbars, sidebars, tabs, menus and sheets.
/// Lists, rows and settings are plain, and glass never sits on glass.
public enum ReolensGlass {
    public static let tileBadgeRadius: CGFloat = 10
}

public extension View {

    /// Apply Liquid Glass to a tile-level badge (camera name pill,
    /// motion-state indicator, save-snapshot HUD). Subtle, never
    /// fights the underlying video.
    func reolensGlassBadge(tint: Color? = nil) -> some View {
        self
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .glassEffect(tint.map { .regular.tint($0.opacity(0.4)) } ?? .regular,
                         in: .rect(cornerRadius: ReolensGlass.tileBadgeRadius))
    }

    /// Only for the recordings screens until they get their new look. Don't use
    /// it in a new view.
    ///
    /// 0.5.1: chips now adopt the interactive Liquid Glass variant so
    /// they morph subtly on press, matching system pill behavior
    /// elsewhere in the OS.
    @ViewBuilder
    func reolensGlassChip(selected: Bool = false, tint: Color = .accentColor) -> some View {
        if selected {
            self
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .glassEffect(.regular.tint(tint.opacity(0.55)).interactive(),
                             in: .capsule)
        } else {
            self
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .glassEffect(.regular.interactive(), in: .capsule)
        }
    }

    /// Only for the recordings screens until they get their new look. Don't use
    /// it in a new view: a system toolbar brings its own glass.
    func reolensGlassToolbar() -> some View {
        self.background {
            Rectangle()
                .fill(.clear)
                .glassEffect(.regular, in: .rect(cornerRadius: 0))
        }
    }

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

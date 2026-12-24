import SwiftUI

/// 0.5.0 Theme D2 — Liquid Glass design tokens.
///
/// Centralizes Reolens's adoption of the Liquid Glass
/// material so every surface (toolbars, sidebars, tile chrome,
/// popover, sheets, widgets) renders against the same shape, tint,
/// and corner-radius vocabulary. Pulling the choices into one place
/// keeps the visual language coherent and makes a future tweak a
/// one-file edit. AGENTS.md §1 (platform parity): identical helpers
/// work on macOS, iPadOS, iOS.
public enum ReolensGlass {

    // MARK: - Shape tokens

    public static let tileBadgeRadius: CGFloat = 10
    public static let toolbarItemRadius: CGFloat = 12
    public static let sheetChromeRadius: CGFloat = 18
    public static let cardRadius: CGFloat = 16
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

    /// Apply Liquid Glass to a card-shaped surface (settings rows,
    /// sheet sections, the trust-changed alert).
    func reolensGlassCard() -> some View {
        self.glassEffect(.regular, in: .rect(cornerRadius: ReolensGlass.cardRadius))
    }

    /// Apply Liquid Glass to a sheet's outer chrome — the
    /// rounded-rect title bar + bottom action row that frames the
    /// scrollable content.
    func reolensGlassSheetChrome() -> some View {
        self.glassEffect(.regular, in: .rect(cornerRadius: ReolensGlass.sheetChromeRadius))
    }

    /// Apply Liquid Glass to a button or interactive control so it
    /// reads as a tappable surface even on top of arbitrary content.
    /// Use this on the toolbar's icon-only buttons + the menu-bar
    /// popover's footer buttons.
    func reolensGlassControl(tint: Color? = nil) -> some View {
        self
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .glassEffect(tint.map { .regular.tint($0.opacity(0.35)) } ?? .regular,
                         in: .rect(cornerRadius: ReolensGlass.toolbarItemRadius))
    }

    /// Apply Liquid Glass to a popover or panel background — the
    /// container surface for the menu-bar quick-glance, the snapshot
    /// HUD, etc.
    func reolensGlassPanel() -> some View {
        self.background {
            Rectangle()
                .fill(.clear)
                .glassEffect(.regular, in: .rect(cornerRadius: 0))
                .ignoresSafeArea()
        }
    }

    /// Apply Liquid Glass to a capsule-shaped chip — used by AI
    /// event filter chips, AI-capability badges in Channel Settings,
    /// and the bookmark-tag pills on recording rows.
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

    /// Apply Liquid Glass to a toolbar / header bar that lives above
    /// scrollable content. Differs from `reolensGlassPanel` in that
    /// it doesn't ignore safe area — the bar sits inside its
    /// parent's layout.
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
                .background(.black.opacity(0.35), in: shape)
        } else {
            background(.quaternary, in: shape)
        }
    }

    /// Group a related set of glass surfaces so they morph together
    /// when they overlap during gestures or transitions.
    func reolensGlassContainer<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        GlassEffectContainer { content() }
    }
}

/// 0.5.0 — `GlassEffectContainer` wrapper for grouping multiple
/// glass-surfaced views. Use this around clusters of small glass
/// chips/buttons so the continuous-morph effect can blend them
/// when they overlap (filter chip rows, the recordings toolbar, the
/// detail-view action bar).
public struct ReolensGlassGroup<Content: View>: View {
    @ViewBuilder var content: Content
    public init(@ViewBuilder _ content: () -> Content) { self.content = content() }
    public var body: some View {
        GlassEffectContainer { content }
    }
}

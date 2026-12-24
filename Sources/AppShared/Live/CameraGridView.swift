import CoreGraphics

/// Tile sizes, apart from the view so they can be tested.
enum GridLayout {
    static let adaptiveSpacing: CGFloat = 12
    static let fixedSpacing: CGFloat = 8
    private static let minTileWidth: CGFloat = 280

    /// As many tiles as fit side by side, stretched to fill the width.
    static func adaptive(width: CGFloat) -> (columns: Int, tileWidth: CGFloat) {
        let available = max(0, width - 2 * adaptiveSpacing)
        let columns = max(1, Int((available + adaptiveSpacing) / (minTileWidth + adaptiveSpacing)))
        let gaps = CGFloat(columns - 1) * adaptiveSpacing
        return (columns, max(0, (available - gaps) / CGFloat(columns)))
    }

    /// The widest 16:9 tile that fits `columns` across and `rows` down.
    static func fixedTileWidth(in size: CGSize, columns: Int, rows: Int) -> CGFloat {
        let width = (size.width - fixedSpacing * CGFloat(columns + 1)) / CGFloat(columns)
        let height = (size.height - fixedSpacing * CGFloat(rows + 1)) / CGFloat(rows)
        return max(0, min(width, height * 16 / 9))
    }
}

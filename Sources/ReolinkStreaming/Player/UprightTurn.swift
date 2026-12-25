import CoreGraphics
import Foundation
import ReolinkAPI

extension StreamKind {
    /// Which stream of the camera an address from `StreamURLs` asks for.
    init(address: URL) {
        self = StreamKind.allCases.first { address.path.hasSuffix("_\($0.rawValue)") } ?? .main
    }

    /// Degrees clockwise that put a frame upright. Some dual-lens cameras send
    /// portrait frames, and turn the main stream the other way than the sub
    /// stream. Landscape frames are upright already.
    func uprightTurn(for frame: CGSize) -> Int {
        guard frame.width > 0, frame.height > frame.width else { return 0 }
        return self == .main ? 270 : 90
    }
}

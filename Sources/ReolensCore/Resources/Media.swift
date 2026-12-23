import Foundation

/// Raw image bytes plus their content type, returned by ``CameraAPI/snapshot(_:channel:)``.
///
/// Not `Codable`: the HTTP facade writes ``bytes`` directly to the response
/// body with the given ``contentType`` rather than wrapping them in the JSON
/// envelope.
public struct ImagePayload: Sendable, Hashable {
    /// Encoded image bytes (typically JPEG).
    public let bytes: Data
    /// MIME type, e.g. `"image/jpeg"`.
    public let contentType: String

    public init(bytes: Data, contentType: String = "image/jpeg") {
        self.bytes = bytes
        self.contentType = contentType
    }
}

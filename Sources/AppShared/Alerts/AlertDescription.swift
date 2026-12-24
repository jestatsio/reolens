import Foundation
import ReolinkAPI

/// The description an alert goes out with, or the one that may follow.
public struct AlertDescription: Sendable {
    /// Ready in time for the alert.
    public var text: String?
    /// Set when there was no text in time. Its value is the text if the
    /// model still finds one, otherwise nil.
    public var late: Task<String?, Never>?

    /// The longest an alert may wait.
    static let limit: Duration = .seconds(3)

    /// Never takes longer than `limit`. The work goes on after that, in `late`.
    static func wait(
        for jpeg: Data,
        detection: DetectionType,
        describer: EventDescriber,
        limit: Duration = limit
    ) async -> AlertDescription {
        let work = Task { () -> String? in
            guard let picture = OnDeviceModel.picture(from: jpeg) else { return nil }
            return await describer.sentence(for: picture, detection: detection)
        }
        let text = await Deadline.value(of: work, within: limit)
        return AlertDescription(text: text, late: text == nil ? work : nil)
    }

    /// The alert's text: the camera name, and the description on its own line.
    public static func body(cameraName: String, description: String?) -> String {
        [cameraName, description].compactMap(\.self).joined(separator: "\n")
    }
}

import Foundation
import ReolinkAPI
import ReolinkBaichuan

extension EventDescriber {
    /// The app's only one, so the model gets one picture at a time.
    public static let shared = EventDescriber(reader: OnDeviceModel()) {
        DescriptionSwitch.isOnNow && OnDeviceModel.availability == .available
    }
}

/// The description an alert goes out with, or the one that may follow.
public struct AlertDescription: Sendable {
    /// Ready in time for the alert.
    public var text: String?
    /// Set when there was no text in time. Its value is the text if the
    /// model still finds one, otherwise nil.
    public var late: Task<String?, Never>?
    /// Read again each time the text is used.
    var isOn: @Sendable () -> Bool = { DescriptionSwitch.isOnNow }

    /// The longest an alert may wait.
    static let limit: Duration = .seconds(3)

    /// The description for one alert, which is also saved on this device, now
    /// or once it comes. Returns at once when there is nothing to wait for.
    static func of(
        _ event: BaichuanEvent,
        jpeg: Data?,
        cameraID: UUID,
        cameraName: String,
        receivedAt: Date,
        isOn: @escaping @Sendable () -> Bool = { DescriptionSwitch.isOnNow },
        writtenHere: Bool,
        describer: EventDescriber = .shared,
        saved: EventDescriptions = .shared,
        events: MotionEventStream = .shared,
        limit: Duration = limit,
        clock: some Clock<Duration> = ContinuousClock()
    ) async -> AlertDescription {
        guard isOn(), writtenHere, let jpeg, case .ai(let tag) = event.kind,
              let detection = DetectionType.fromReolinkString(tag),
              DescriptionRule.promptTag(for: detection) != nil else { return AlertDescription() }
        var description = await wait(for: jpeg, detection: detection, describer: describer, limit: limit, clock: clock)
        description.isOn = isOn
        Task { [description] in
            var text = description.text
            if text == nil { text = await description.late?.value }
            guard let text else { return }
            await save(EventDescription(
                cameraID: cameraID, channel: Int(event.channelID), cameraName: cameraName,
                detection: detection, time: receivedAt, text: text
            ), tag: tag, in: saved, events: events)
        }
        return description
    }

    /// Keeps a text on this device, then sends it to the API's event stream.
    /// Neither happens if descriptions were turned off meanwhile.
    static func save(_ description: EventDescription, tag: String, in saved: EventDescriptions, events: MotionEventStream) async {
        guard await saved.add([description]) else { return }
        await events.publish(.init(
            cameraID: description.cameraID, channel: description.channel,
            kind: .described(tag: tag, text: description.text), timestamp: description.time
        ))
    }

    /// Never takes longer than `limit`. The work goes on after that, in `late`.
    static func wait(
        for jpeg: Data,
        detection: DetectionType,
        describer: EventDescriber,
        limit: Duration = limit,
        clock: some Clock<Duration> = ContinuousClock()
    ) async -> AlertDescription {
        let work = Task { () -> String? in
            guard let picture = OnDeviceModel.picture(from: jpeg) else { return nil }
            return await describer.sentence(for: picture, detection: detection)
        }
        let text = await Deadline.value(of: work, within: limit, clock: clock)
        return AlertDescription(text: text, late: text == nil ? work : nil)
    }

    /// The text for what goes out right now: nil if descriptions were turned
    /// off during the wait.
    func textNow() -> String? {
        isOn() ? text : nil
    }

    /// The alert's text: the camera name, and the description on its own line.
    public static func body(cameraName: String, description: String?) -> String {
        [cameraName, description].compactMap(\.self).joined(separator: "\n")
    }
}

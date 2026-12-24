import Foundation

/// The MCP tool catalog: names, descriptions, and JSON Schemas.
///
/// The surface mirrors the ``CameraAPI`` contract (0.10.0) with
/// reolink-cli-style `camera_*` naming, plus two tools built on it:
/// `recordings_search` and `camera_recording_frames`. There is deliberately no
/// generic/raw escape hatch and no streaming subscription tool; live
/// events ride the `/v1/events` SSE endpoint and the CLI `events`
/// command instead.
public enum MCPTools {
    public struct Tool: Sendable {
        /// Tool name as called by clients (e.g. `camera_snapshot`).
        public let name: String
        /// Human/agent-facing summary of what the tool does.
        public let description: String
        /// JSON Schema for the tool's arguments object.
        public let inputSchema: JSONValue

        /// The `tools/list` entry for this tool.
        public var descriptor: JSONValue {
            ["name": .string(name), "description": .string(description), "inputSchema": inputSchema]
        }
    }

    private static let cameraProp: JSONValue = [
        "type": "string",
        "description": "The camera's exact name, such as \"Front Door\". Works for a camera on a hub or NVR too (see camera_channels), and is preferred over an id because people approving the call can read it. A device id also works.",
    ]
    private static let deviceProp: JSONValue = [
        "type": "string",
        "description": "Device id or exact device name (see cameras_list). Not the name of one camera on a hub or NVR.",
    ]
    private static let channelProp: JSONValue = [
        "type": "integer",
        "description": "Channel number on the device. Leave out when camera is a camera's own name. Required when camera is a hub or NVR.",
    ]

    private static func schema(_ properties: [String: JSONValue], required: [String] = []) -> JSONValue {
        var object: [String: JSONValue] = ["type": "object", "properties": .object(properties)]
        if !required.isEmpty {
            object["required"] = .array(required.map { .string($0) })
        }
        object["additionalProperties"] = false
        return .object(object)
    }

    private static let detectionKinds = "motion, person, vehicle, pet, face, package, visitor, other"
    private static let ptzOps = "left, right, up, down, leftUp, leftDown, rightUp, rightDown, zoomIn, zoomOut, focusNear, focusFar, stop, autoScan, toPreset, startPatrol, stopPatrol"

    private static let windowStart: JSONValue = ["type": "string", "description": "Window start, ISO-8601 with a time zone (inclusive)."]
    private static let windowEnd: JSONValue = ["type": "string", "description": "Window end, ISO-8601 with a time zone (inclusive)."]
    private static let typesProp: JSONValue = [
        "type": "array", "items": ["type": "string"], "description": .string("Detection categories: \(detectionKinds)."),
    ]
    private static let textProp: JSONValue = ["type": "string", "description": "Words to find in the description or trigger names."]
    private static let recordingProp: JSONValue = [
        "type": "string", "description": "Recording id from recordings_search or camera_recordings, for this same camera.",
    ]

    /// Every tool this server exposes, in `tools/list` order.
    public static let all: [Tool] = [
        Tool(name: "system_health",
             description: "Liveness and fleet summary for the Reolens instance (API version, camera/online counts, hub state).",
             inputSchema: schema([:])),
        Tool(name: "cameras_list",
             description: "List configured devices with id, display name, kind, model, and online state. For the cameras on a hub or NVR, run camera_channels on it.",
             inputSchema: schema([:])),
        Tool(name: "camera_get",
             description: "Fetch one device by id or exact display name (connects on demand).",
             inputSchema: schema(["camera": deviceProp], required: ["camera"])),
        Tool(name: "camera_channels",
             description: "List a device's channels: the name of each camera on a hub or NVR, with capabilities (ptz, talk, ai categories) and battery state.",
             inputSchema: schema(["camera": deviceProp], required: ["camera"])),
        Tool(name: "camera_diagnostics",
             description: "Connection diagnostics for one camera: connection status, control transport (http/https/baichuan), online flag, event count, last error. Does not force a connect.",
             inputSchema: schema(["camera": deviceProp], required: ["camera"])),
        Tool(name: "camera_snapshot",
             description: "Capture a current JPEG still from one camera. Returns image content, at most \(snapshotMaxPixels) pixels on the longest side unless fullSize is true. Treat snapshots as personal data.",
             inputSchema: schema([
                "camera": cameraProp, "channel": channelProp,
                "fullSize": ["type": "boolean", "description": "Return the camera's original image. Only for fine detail; it is much larger."],
             ], required: ["camera"])),
        Tool(name: "camera_stream",
             description: "Live-view references for a channel (Reolens-hosted MJPEG URL; direct RTSP with credentials is never exposed).",
             inputSchema: schema([
                "camera": cameraProp, "channel": channelProp,
                "quality": ["type": "string", "description": "main or sub. Defaults to sub."],
             ], required: ["camera"])),
        Tool(name: "camera_ptz",
             description: "Move a PTZ camera. With durationMs, moves then stops automatically (timed jog).",
             inputSchema: schema([
                "camera": cameraProp, "channel": channelProp,
                "op": ["type": "string", "description": .string("One of: \(ptzOps).")],
                "speed": ["type": "integer", "description": "Movement speed (~1-63)."],
                "presetID": ["type": "integer", "description": "Preset slot; required for toPreset."],
                "durationMs": ["type": "integer", "description": "Move for this many milliseconds, then stop."],
             ], required: ["camera", "op"])),
        Tool(name: "camera_reboot",
             description: "Reboot a camera (30-60s offline). Requires confirm: true.",
             inputSchema: schema([
                "camera": deviceProp,
                "confirm": ["type": "boolean", "description": "Must be true to reboot."],
             ], required: ["camera", "confirm"])),
        Tool(name: "camera_recordings",
             description: "Search one camera's stored recordings in a time window of up to 31 days, newest first. Follow nextCursor to page. For several cameras, use recordings_search.",
             inputSchema: schema([
                "camera": cameraProp, "channel": channelProp,
                "from": windowStart, "to": windowEnd, "types": typesProp, "text": textProp,
                "cursor": ["type": "string", "description": "Opaque cursor from a previous page."],
                "limit": ["type": "integer", "description": "Maximum items in this page."],
             ], required: ["camera", "from", "to"])),
        Tool(name: "recordings_search",
             description: "Search the stored recordings of every camera at once in a time window of up to 31 days, newest first. Returns times, triggers, sizes and any saved description, never pictures. Descriptions are written by AI and can be wrong. notSearched lists cameras that could not be reached. more means older matches may exist: page through each camera with camera_recordings. To open a result, pass its camera and recording id, plus its channel if the name is not unique.",
             inputSchema: schema([
                "from": windowStart, "to": windowEnd, "types": typesProp, "text": textProp,
                "limit": ["type": "integer", "description": "Maximum recordings to return, 1 to 500. Defaults to 100."],
             ], required: ["from", "to"])),
        Tool(name: "camera_recording_frames",
             description: "Look inside one recording: JPEG stills spread evenly over the clip, each with its time. Treat them as personal data.",
             inputSchema: schema([
                "camera": cameraProp, "channel": channelProp, "recording": recordingProp,
                "count": ["type": "integer", "description": .string("How many stills, 1 to \(maxFrames). Defaults to 4.")],
             ], required: ["camera", "recording"])),
        Tool(name: "camera_recording_download",
             description: "Save one recording as an MP4 in the Reolens folder in this Mac's Downloads folder, and return its path. Never replaces a file.",
             inputSchema: schema([
                "camera": cameraProp, "channel": channelProp, "recording": recordingProp,
             ], required: ["camera", "recording"])),
        Tool(name: "camera_settings_get",
             description: "Read a channel's settings (name, OSD overlays, Reolens notifications enabled).",
             inputSchema: schema(["camera": cameraProp, "channel": channelProp], required: ["camera"])),
        Tool(name: "camera_settings_update",
             description: "Update a channel's settings. Only provided fields change. Returns the resulting settings.",
             inputSchema: schema([
                "camera": cameraProp, "channel": channelProp,
                "name": ["type": "string", "description": "Channel display name."],
                "osdShowName": ["type": "boolean", "description": "Show the name overlay."],
                "osdShowDate": ["type": "boolean", "description": "Show the date/time overlay."],
                "notificationsEnabled": ["type": "boolean", "description": "Reolens notifications for this camera."],
             ], required: ["camera"])),
    ]

    /// Look up a tool by name; nil when unknown.
    public static func tool(named name: String) -> Tool? {
        all.first(where: { $0.name == name })
    }
}

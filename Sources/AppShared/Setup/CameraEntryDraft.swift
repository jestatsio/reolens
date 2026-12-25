import Foundation
import ReolinkAPI

/// The raw add-camera form fields plus a pure validator behind `AddCameraView`,
/// so the rules and the error wording are defined exactly once (AGENTS.md §6).
/// Replaces the old "build a `CameraEntry` from raw text and append blindly"
/// path.
///
/// All field-error strings are static — the user's typed value is never echoed
/// back into a message (AGENTS.md §3). The validator explicitly rejects
/// scheme-prefixed and `user:pass@host` input so credentials can't end up
/// embedded in the stored host.
public struct CameraEntryDraft: Sendable {
    public var displayName: String
    public var host: String
    /// Raw port text from the field; parsed and range-checked here.
    public var port: String
    public var username: String
    public var useHTTPS: Bool
    public var preferredCodec: VideoCodec
    /// The control plane discovery detected for this device, when it came from
    /// a scan. Carried into the stored `CameraEntry` so a
    /// web-API-off (`.baichuan`) camera connects straight over port 9000 on its
    /// very first connect instead of burning the HTTP→HTTPS refusal budget
    /// first (GitHub #76). `nil` for manual entry (unknown until first connect).
    public var controlTransport: ControlTransport?

    public init(
        displayName: String,
        host: String,
        port: String,
        username: String,
        useHTTPS: Bool = false,
        preferredCodec: VideoCodec = .h264,
        controlTransport: ControlTransport? = nil
    ) {
        self.displayName = displayName
        self.host = host
        self.port = port
        self.username = username
        self.useHTTPS = useHTTPS
        self.preferredCodec = preferredCodec
        self.controlTransport = controlTransport
    }

    /// To change a camera that is in the list.
    init(_ entry: CameraEntry) {
        self.init(
            displayName: entry.displayName, host: entry.host, port: String(entry.port),
            username: entry.username, useHTTPS: entry.useHTTPS, preferredCodec: entry.preferredCodec
        )
    }

    func isAddress(of entry: CameraEntry) -> Bool {
        host.trimmingCharacters(in: .whitespacesAndNewlines) == entry.host
            && port.trimmingCharacters(in: .whitespacesAndNewlines) == String(entry.port) && useHTTPS == entry.useHTTPS
    }

    /// A camera found by a scan. Without a name, it gets its address.
    init(_ device: DiscoveredDevice, username: String) {
        self.init(
            displayName: device.name ?? "",
            host: device.host,
            // 9000 is the Baichuan listener, not a web API port: the stored
            // `.baichuan` transport already sends the connect there (GitHub #76).
            port: device.controlTransport == .baichuan ? "80" : String(device.port),
            username: username,
            // The scan knows which one answered. Following it keeps the password
            // from going out over plain HTTP first.
            useHTTPS: device.controlTransport == .https,
            controlTransport: device.controlTransport
        )
    }

    static let alreadyAdded = "A camera at this address is already added."

    public enum Field: Hashable, Sendable { case host, port, username }

    public enum Result: Sendable {
        case valid(CameraEntry)
        case invalid([Field: String])
    }

    /// Validate against the cameras already in the store (for duplicate
    /// detection). Returns a ready-to-store `CameraEntry` with trimmed fields,
    /// or per-field error messages.
    public func validate(existing: [CameraEntry]) -> Result {
        var errors: [Field: String] = [:]

        let trimmedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedHost.isEmpty {
            errors[.host] = "Enter the camera's IP address or hostname."
        } else if trimmedHost.contains("://") {
            errors[.host] = "Enter just the address — no http:// or https:// prefix."
        } else if trimmedHost.contains(" ") {
            errors[.host] = "The address can't contain spaces."
        } else if trimmedHost.contains("@") {
            errors[.host] = "Enter just the address — put the username and password in their own fields."
        } else if trimmedHost.contains(where: { "/?#".contains($0) }) {
            errors[.host] = "Enter just the address, with nothing after it."
        } else if trimmedHost.contains(":"), !(trimmedHost.hasPrefix("[") && trimmedHost.hasSuffix("]")) {
            errors[.host] = trimmedHost.count(where: { $0 == ":" }) == 1 || trimmedHost.contains("]")
                ? "Enter just the address, and put the port in its own field."
                : "Put square brackets around an IPv6 address."
        } else if URL(string: "rtsp://a:b@\(trimmedHost):554/")?.host()?.isEmpty != false {
            errors[.host] = "That isn't a valid address."
        }

        let trimmedPort = port.trimmingCharacters(in: .whitespacesAndNewlines)
        let portValue = Int(trimmedPort)
        if portValue == nil || !(1...65535).contains(portValue!) {
            errors[.port] = "Port must be a number from 1 to 65535."
        }

        let trimmedUser = username.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedUser.isEmpty {
            errors[.username] = "Enter the camera's username."
        }

        // Duplicate check only when the address fields are otherwise valid.
        if errors[.host] == nil, errors[.username] == nil, let portValue {
            let duplicate = existing.first { entry in
                entry.isAt(host: trimmedHost, port: portValue, username: trimmedUser)
                    // `.https` on a draft means the scan, which tries HTTP first, got no
                    // Reolink answer on port 80, so a port 80 entry is this camera (saved
                    // by hand or by an older Mac before the fallback to HTTPS).
                    || (controlTransport == .https && entry.isAt(host: trimmedHost, port: 80, username: trimmedUser))
            }
            if let duplicate {
                errors[.host] = "“\(duplicate.displayName)” is already added at this address."
            }
        }

        guard errors.isEmpty, let portValue else { return .invalid(errors) }

        let trimmedName = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let entry = CameraEntry(
            displayName: trimmedName.isEmpty ? trimmedHost : trimmedName,
            host: trimmedHost,
            port: portValue,
            username: trimmedUser,
            useHTTPS: useHTTPS,
            preferredCodec: preferredCodec,
            controlTransport: controlTransport
        )
        return .valid(entry)
    }
}

extension CameraEntry {
    /// Whether this is the camera at that address, with that user. Adding it
    /// again, by hand or by joining two lists, would make a duplicate.
    func isAt(host: String, port: Int, username: String) -> Bool {
        self.host.trimmingCharacters(in: .whitespacesAndNewlines)
            .caseInsensitiveCompare(host.trimmingCharacters(in: .whitespacesAndNewlines)) == .orderedSame
            && self.port == port
            && self.username.caseInsensitiveCompare(username) == .orderedSame
    }

    func isAt(_ other: CameraEntry) -> Bool {
        isAt(host: other.host, port: other.port, username: other.username)
    }

    /// Whether a session for one still works for the other.
    func isReached(like other: CameraEntry) -> Bool {
        host == other.host && port == other.port && username == other.username && useHTTPS == other.useHTTPS
    }

    /// Takes over where the other one is and how it is reached. An entry from the
    /// form doesn't know how yet, and then the next connection finds out.
    mutating func move(to other: CameraEntry) {
        host = other.host
        port = other.port
        useHTTPS = other.useHTTPS
        controlTransport = other.controlTransport
    }

    /// With the certificate fingerprint of the same camera in another list, if
    /// this one has none. Without one, the next connection would trust any certificate.
    func trusting(_ other: CameraEntry?) -> CameraEntry {
        var camera = self
        camera.tlsFingerprint = tlsFingerprint ?? other?.tlsFingerprint
        return camera
    }
}

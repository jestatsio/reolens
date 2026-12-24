import Foundation

public enum CGIAction: Int, Sendable, Codable {
    case get = 0
    case getDetailed = 1
}

public struct CGICommand<Param: Encodable & Sendable>: Encodable, Sendable {
    public let cmd: String
    public let action: CGIAction
    public let param: Param

    public init(cmd: String, action: CGIAction = .get, param: Param) {
        self.cmd = cmd
        self.action = action
        self.param = param
    }
}

public struct EmptyParam: Codable, Sendable {
    public init() {}
}

public struct ChannelParam: Codable, Sendable {
    public let channel: Int
    public init(channel: Int = 0) { self.channel = channel }
}

public struct CGIResponse<Value: Decodable & Sendable>: Decodable, Sendable {
    public let cmd: String
    public let code: Int
    public let value: Value?
    public let error: CGIError?

    public var isSuccess: Bool { code == 0 }
}

public struct CGIError: Decodable, Sendable, Error, CustomStringConvertible {
    public let rspCode: Int
    public let detail: String?

    public init(rspCode: Int, detail: String? = nil) {
        self.rspCode = rspCode
        self.detail = detail
    }

    public var description: String {
        let known = CGIErrorCode(rawValue: rspCode).map { ": \($0.description)" } ?? ""
        return "Reolink error \(rspCode)\(known)\(detail.map { " — \($0)" } ?? "")"
    }
}

/// How the app reads a refusal. Firmware doesn't agree on the codes, so the
/// camera's words count too.
extension CGIError {
    /// The camera dropped the login, so one new login helps.
    public var asksForLogin: Bool {
        switch CGIErrorCode(rawValue: rspCode) {
        case .loginRequired, .tokenError: return true
        // A Home Hub Pro sends this one without a detail for a dropped login.
        // With one it's a protocol error, which some cameras answer to the same
        // command every time.
        case .protocolError where detail?.isEmpty ?? true: return true
        default: return says("please login first")
        }
    }

    /// The camera refuses the account or its password. Trying again gets the
    /// account locked.
    public var refusesLogin: Bool {
        switch CGIErrorCode(rawValue: rspCode) {
        case .invalidUser, .invalidUserName, .invalidPassword, .accountNotActivated: return true
        default: return isAccountLocked || says("invalid user") || says("password wrong")
        }
    }

    /// Mostly a wrong password, but a hub that is starting up says it too.
    public var isLoginFailed: Bool {
        rspCode == CGIErrorCode.loginFailed.rawValue || says("login failed")
    }

    public var isAccountLocked: Bool {
        switch CGIErrorCode(rawValue: rspCode) {
        case .userLocked, .accountLocked: return true
        default: return says("login has been locked")
        }
    }

    public var isTooManyLogins: Bool {
        switch CGIErrorCode(rawValue: rspCode) {
        case .tooManySessions, .tooManyLogins, .ipLimitReached: return true
        default: return false
        }
    }

    private func says(_ text: String) -> Bool {
        detail?.range(of: text, options: .caseInsensitive) != nil
    }
}

/// Reolink's published table, without the codes that nobody can act on. Those
/// show their number.
public enum CGIErrorCode: Int, Sendable {
    case missingParameters = -1
    case outOfMemory = -2
    case tooManySessions = -5
    case loginRequired = -6
    case loginFailed = -7
    case operationTimeout = -8
    case notSupport = -9
    case protocolError = -10
    case readSettingsFailed = -12
    case saveSettingsFailed = -13
    case allocationFailed = -14
    case receiveFailed = -17
    case tokenError = -21
    case invalidUser = -27
    case upgradeInProgress = -31
    case ipConflict = -32
    case deviceOffline = -99
    case tooManyLogins = -105
    case ipLimitReached = -500
    case userLocked = -501
    case invalidUserName = -503
    case invalidPassword = -504
    case accountLocked = -506
    case accountNotActivated = -507

    public var description: String {
        switch self {
        case .missingParameters: return "Missing parameters"
        case .outOfMemory, .allocationFailed: return "Out of memory"
        case .tooManySessions: return "Too many sessions"
        case .loginRequired: return "Login required"
        case .loginFailed: return "Login failed"
        case .operationTimeout: return "Operation timeout"
        case .notSupport: return "Not supported"
        case .protocolError: return "Protocol error"
        case .readSettingsFailed: return "Couldn't read the settings"
        case .saveSettingsFailed: return "Couldn't save the settings"
        case .receiveFailed: return "Receive failed"
        case .tokenError: return "Token error"
        case .invalidUser: return "Invalid user"
        case .upgradeInProgress: return "Firmware update in progress"
        case .ipConflict: return "IP address conflict"
        case .deviceOffline: return "Camera offline"
        case .tooManyLogins: return "Too many logins"
        case .ipLimitReached: return "IP limit reached"
        case .userLocked: return "User locked"
        case .invalidUserName: return "Invalid user name"
        case .invalidPassword: return "Invalid password"
        case .accountLocked: return "Account locked"
        case .accountNotActivated: return "Account not activated"
        }
    }
}

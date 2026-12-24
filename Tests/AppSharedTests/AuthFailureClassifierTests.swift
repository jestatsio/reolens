import Testing
import Foundation
import ReolinkAPI
@testable import AppShared

/// `CameraSession.isAuthFailure(_:)` decides whether a failed `connect()`
/// attempt ends the connect at once. Too eager, and a camera that is starting
/// up looks like a wrong password; too patient, and a wrong password locks the
/// account. The codes are literals on purpose, so that a mistake in
/// `CGIErrorCode` can't hide here.
@Suite("CameraSession.isAuthFailure classifier")
struct AuthFailureClassifierTests {

    /// Every refusal here reads the same from a login and from a command.
    private func bothWays(_ rspCode: Int, _ detail: String?) -> [ReolinkClientError] {
        let error = CGIError(rspCode: rspCode, detail: detail)
        return [.loginFailed(error), .commandFailed(cmd: "GetDevInfo", error: error)]
    }

    @Test("Stop at once", arguments: [
        (-27, nil), (-501, nil), (-503, nil), (-504, nil), (-506, nil), (-507, nil),
        (-1, "invalid user"), (-7, "Password Wrong"), (-7, "Login has been locked for 5 minutes"),
    ] as [(Int, String?)])
    func stops(rspCode: Int, detail: String?) {
        for error in bothWays(rspCode, detail) { #expect(CameraSession.isAuthFailure(error)) }
    }

    @Test("Try again", arguments: [
        // Not enough by itself; `CGIClient` counts it.
        (-7, "login failed"),
        (-6, "please login first"), (-5, nil), (-105, nil), (-10, nil), (-14, nil), (-21, nil), (-77, nil),
    ] as [(Int, String?)])
    func retries(rspCode: Int, detail: String?) {
        for error in bothWays(rspCode, detail) { #expect(!CameraSession.isAuthFailure(error)) }
    }

    @Test("HTTP 401 and 403 stop at once, other statuses don't")
    func http() {
        for status in [401, 403] { #expect(CameraSession.isAuthFailure(ReolinkClientError.http(status: status, body: nil))) }
        for status in [404, 503] { #expect(!CameraSession.isAuthFailure(ReolinkClientError.http(status: status, body: nil))) }
    }

    @Test("A login answer without a reason, and network errors, are tried again")
    func otherErrors() {
        #expect(!CameraSession.isAuthFailure(ReolinkClientError.loginFailed(nil)))
        #expect(ConnectFailureMessage.classify(ReolinkClientError.loginFailed(nil)) == .unreadable)
        #expect(!CameraSession.isAuthFailure(URLError(.timedOut)))
    }

    // MARK: - What the person reads

    private func message(_ rspCode: Int, _ detail: String? = nil) -> String {
        ConnectFailureMessage.text(for: ReolinkClientError.loginFailed(CGIError(rspCode: rspCode, detail: detail)))
    }

    @Test("A wrong password points to the settings", arguments: [-7, -27, -503, -504])
    func wrongPassword(rspCode: Int) {
        #expect(message(rspCode) == "The camera rejected the saved password. Update it in Settings → Cameras.")
    }

    @Test("A locked account and too many logins say to wait, not to type the password again")
    func waitingHelps() {
        let locked = [message(-501), message(-506), message(-7, "Login has been locked, 5 minutes")]
        let crowded = [message(-5), message(-105), message(-500)]
        #expect(Set(locked).count == 1)
        #expect(Set(crowded).count == 1)
        #expect(locked[0] != crowded[0])
        for text in [locked[0], crowded[0]] {
            #expect(text.lowercased().contains("wait"))
            // The live tile offers "Update Password" for a reason with these words.
            #expect(!text.lowercased().contains("password") && !text.lowercased().contains("auth"))
        }
    }

    @Test("A camera that answers with another error isn't called unreachable")
    func cameraError() {
        #expect(message(-14) == "The camera reported a problem: Out of memory (error -14).")
        #expect(message(-77) == "The camera reported a problem (error -77).")
        #expect(message(-507).contains("not activated"))
    }

    @Test("A camera that answers something else isn't called unreachable either")
    func otherAnswers() {
        #expect(ConnectFailureMessage.text(for: ReolinkClientError.http(status: 500, body: "x"))
            == "The camera reported a problem (HTTP 500).")
        for error in [ReolinkClientError.malformedResponse("x"), .emptyResponse] {
            #expect(ConnectFailureMessage.text(for: error).hasPrefix("Couldn't read the camera's response."))
        }
    }

    @Test("A failed download names no address, and a full disk keeps the system's text")
    func safeText() {
        let request = URLError(.serverCertificateUntrusted, userInfo: [NSLocalizedDescriptionKey: "“192.168.1.40”"])
        let player = NSError(domain: "AVFoundationErrorDomain", code: -11800, userInfo: [
            NSLocalizedDescriptionKey: "“192.168.1.40”", NSUnderlyingErrorKey: request as NSError,
        ])
        for error in [request, player] as [any Error] {
            #expect(!ConnectFailureMessage.safeText(for: error).contains("192.168"))
        }
        let disk = CocoaError(.fileWriteOutOfSpace)
        #expect(ConnectFailureMessage.safeText(for: disk) == disk.localizedDescription)
    }

    @Test("No message repeats what the camera or the system wrote (AGENTS.md §3)")
    func carriesNothingPrivate() {
        let url = "http://192.168.1.40/cgi-bin/api.cgi?cmd=Login&token=s3cr3t"
        let urlError = URLError(.serverCertificateUntrusted, userInfo: [
            NSURLErrorFailingURLStringErrorKey: url,
            NSLocalizedDescriptionKey: "a server that is pretending to be “192.168.1.40”",
        ])
        let detail = "admin s3cr3t 192.168.1.40"
        var texts = [-1, -5, -7, -27, -77, -506].map { message($0, detail) }
        texts.append(ConnectFailureMessage.text(for: ReolinkClientError.transport(urlError)))
        // Settings screens show this one.
        texts.append(ReolinkClientError.transport(urlError).description)
        for text in texts {
            for secret in ["192.168", "admin", "s3cr3t", "token"] {
                #expect(!text.contains(secret), "\(text) leaks \(secret)")
            }
        }
    }
}

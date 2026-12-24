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
        #expect(!CameraSession.isAuthFailure(URLError(.timedOut)))
    }
}

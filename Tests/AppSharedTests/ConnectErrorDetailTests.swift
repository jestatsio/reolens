import Testing
import Foundation
import ReolinkAPI
@testable import AppShared

/// The connect log used to keep only `localizedDescription`, so every dropped
/// connection read "The network connection was lost." Pin the codes that tell
/// one cause from another, and that nothing private rides along with them.
@Suite("ConnectErrorDetail")
struct ConnectErrorDetailTests {

    /// Shaped like a real URLSession failure, including the failing URL that
    /// carries the host and session token.
    private static func connectionLost() -> URLError {
        let failingURL = "http://192.168.178.40/cgi-bin/api.cgi?cmd=GetDevInfo&token=s3cr3t"
        let cfNetwork = NSError(domain: "kCFErrorDomainCFNetwork", code: -1005, userInfo: [
            "_kCFStreamErrorDomainKey": 1,
            "_kCFStreamErrorCodeKey": 54,
            NSURLErrorFailingURLStringErrorKey: failingURL,
        ])
        return URLError(.networkConnectionLost, userInfo: [
            NSUnderlyingErrorKey: cfNetwork,
            NSURLErrorFailingURLStringErrorKey: failingURL,
            NSLocalizedDescriptionKey: "The network connection was lost.",
        ])
    }

    @Test("names the request, transport, time, and every code in the chain")
    func fullLine() {
        let line = ConnectErrorDetail.text(
            request: "Login", useHTTPS: false, elapsed: .milliseconds(12), error: Self.connectionLost()
        )
        #expect(line == "Login over HTTP, 12 ms: NSURLErrorDomain -1005 caused by kCFErrorDomainCFNetwork -1005 (stream 1/54)")
    }

    @Test("a transport-wrapped error reads the same as the raw one")
    func unwrapsTransport() {
        let raw = Self.connectionLost()
        #expect(ConnectErrorDetail.codes(for: ReolinkClientError.transport(raw)) == ConnectErrorDetail.codes(for: raw))
    }

    @Test("camera-side rejections keep their code")
    func cameraRejections() {
        #expect(ConnectErrorDetail.codes(for: ReolinkClientError.http(status: 404, body: "x")) == "HTTP status 404")
        #expect(ConnectErrorDetail.codes(for: ReolinkClientError.loginFailed(CGIError(rspCode: -20))) == "login rejected, rspCode -20")
        #expect(ConnectErrorDetail.codes(for: ReolinkClientError.commandFailed(cmd: "GetDevInfo", error: CGIError(rspCode: -9))) == "command rejected, rspCode -9")
    }

    @Test("never carries the host, URL, token, or response text (AGENTS.md §3, §11)")
    func carriesNothingPrivate() {
        let errors: [any Error] = [
            Self.connectionLost(),
            ReolinkClientError.transport(Self.connectionLost()),
            // Apple's text for a camera with its own certificate names the host.
            URLError(.serverCertificateUntrusted, userInfo: [
                NSLocalizedDescriptionKey: "You might be connecting to a server that is pretending to be “192.168.178.40”.",
            ]),
            ReolinkClientError.http(status: 500, body: "admin s3cr3t 192.168.178.40"),
            ReolinkClientError.malformedResponse("token s3cr3t from 192.168.178.40"),
            ReolinkClientError.loginFailed(CGIError(rspCode: -20, detail: "admin s3cr3t")),
            ReolinkClientError.commandFailed(cmd: "Login", error: CGIError(rspCode: -1, detail: "admin s3cr3t")),
        ]
        for error in errors {
            let line = ConnectErrorDetail.text(request: "Login", useHTTPS: true, elapsed: .zero, error: error)
            for secret in ["192.168", "s3cr3t", "admin", "token", "://"] {
                #expect(!line.contains(secret), "\(line) leaks \(secret)")
            }
        }
    }

    @Test("a blocked local network has its own message; a dropped connection doesn't blame the network")
    func failureMessages() {
        // No test can make the OS deny access, so pin the wording by reason and
        // check that an ordinary failure isn't mistaken for a denial.
        #expect(ConnectFailureMessage.text(for: .localNetworkDenied).contains("Local Network"))
        #expect(!ConnectErrorDetail.isLocalNetworkDenied(Self.connectionLost()))
        #expect(ConnectFailureMessage.classify(Self.connectionLost()) == .generic)
        #expect(ConnectFailureMessage.classify(URLError(.notConnectedToInternet)) == .offline)
    }
}

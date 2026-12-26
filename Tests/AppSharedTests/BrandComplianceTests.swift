import Foundation
#if os(macOS)
import AppKit
#endif
import ReolinkAPI
import ReolinkBaichuan
import Testing
@testable import AppShared

@Suite("Brand and App Store compliance copy")
struct BrandComplianceTests {
    @Test("legal URLs point to live reolens.io privacy and support pages")
    func legalURLs() {
        #expect(AppLegalLinks.privacyPolicyURL.absoluteString == "https://reolens.io/privacy")
        #expect(AppLegalLinks.supportURL.absoluteString == "https://reolens.io/support")
    }

    @Test("disclaimers state independence and trademark ownership")
    func disclaimers() {
        #expect(AppLegalLinks.shortDisclaimer.localizedCaseInsensitiveContains("not affiliated"))
        #expect(AppLegalLinks.fullDisclaimer.localizedCaseInsensitiveContains("J&E Stats"))
        #expect(AppLegalLinks.fullDisclaimer.localizedCaseInsensitiveContains("not affiliated"))
        #expect(AppLegalLinks.fullDisclaimer.localizedCaseInsensitiveContains("trademark"))
    }

    @Test("connect failure copy avoids internal Baichuan protocol name")
    func connectFailureCopyScrubbed() {
        let bothRefused = ConnectFailureMessage.text(for: .refusedPort, bothWebPortsRefused: true)
        #expect(!bothRefused.localizedCaseInsensitiveContains("baichuan"))
        #expect(bothRefused.contains("local protocol port"))
    }

    @Test("categorizeBaichuanFailure never exposes internal Baichuan name in diagnostics")
    func baichuanErrorDescriptionsScrubbed() {
        let cases: [BaichuanError] = [
            .connectionFailed("refused"),
            .loginFailed(reason: "denied"),
            .loginRefused,
            .unexpectedReply(msgID: 1, code: 500),
            .timedOut(stage: "login"),
            .notLoggedIn,
            .malformed("trunc"),
            .cancelled,
        ]
        for err in cases {
            let categorized = AppError.categorizeBaichuanFailure(err)
            #expect(!categorized.description.localizedCaseInsensitiveContains("baichuan"))
            #expect(!(categorized.errorDescription ?? "").localizedCaseInsensitiveContains("baichuan"))
        }
    }

    @Test("CGIError description uses neutral Camera error wording")
    func cgiErrorDescriptionScrubbed() {
        let desc = CGIError(rspCode: -7, detail: "denied").description
        #expect(desc.hasPrefix("Camera error -7"))
        #expect(!desc.localizedCaseInsensitiveContains("reolink"))
    }

    @Test("iOS Info.plist Photos usage description covers both snapshots and clips")
    func iosInfoPlistPhotosUsageCoversClips() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let plistURL = repoRoot.appending(path: "AppiOS/Resources/Info.plist")
        let data = try Data(contentsOf: plistURL)
        let plist = try #require(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        let photos = try #require(plist["NSPhotoLibraryAddUsageDescription"] as? String)
        #expect(photos.localizedCaseInsensitiveContains("snapshots"))
        #expect(photos.localizedCaseInsensitiveContains("clips"))
        let ats = try #require(plist["NSAppTransportSecurity"] as? [String: Any])
        #expect(ats["NSAllowsLocalNetworking"] as? Bool == true)
        #expect(ats["NSAllowsArbitraryLoads"] == nil)
    }

    @Test("macOS App Store targets declare PrivacyInfo.xcprivacy and clean Info.plist")
    func macTargetBundlesPrivacyManifest() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let projectYML = try String(contentsOf: repoRoot.appending(path: "AppiOS/project.yml"), encoding: .utf8)
        let macBlockRange = try #require(projectYML.range(of: "  ReolensMac:"))
        let widgetsBlockRange = try #require(projectYML.range(of: "  ReolensMacWidgets:"))
        let macSection = String(projectYML[macBlockRange.lowerBound..<widgetsBlockRange.lowerBound])
        #expect(
            macSection.contains("PrivacyInfo.xcprivacy"),
            "ReolensMac must bundle PrivacyInfo.xcprivacy for Mac App Store ITMS-91053 compliance"
        )
        #expect(FileManager.default.fileExists(atPath: repoRoot.appending(path: "AppiOS/Resources/PrivacyInfo.xcprivacy").path))
        #expect(FileManager.default.fileExists(atPath: repoRoot.appending(path: "AppiOS/Widgets/PrivacyInfo.xcprivacy").path))

        let macPlistURL = repoRoot.appending(path: "AppiOS/MacResources/Info.plist")
        let data = try Data(contentsOf: macPlistURL)
        let plist = try #require(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        let localNet = try #require(plist["NSLocalNetworkUsageDescription"] as? String)
        let mic = try #require(plist["NSMicrophoneUsageDescription"] as? String)
        #expect(!localNet.localizedCaseInsensitiveContains("reolink"))
        #expect(!mic.localizedCaseInsensitiveContains("reolink"))
        let ats = try #require(plist["NSAppTransportSecurity"] as? [String: Any])
        #expect(ats["NSAllowsLocalNetworking"] as? Bool == true)
        #expect(ats["NSAllowsArbitraryLoads"] == nil)
    }

    #if os(macOS)
    @Test("macOS AboutView link rows fit within the 360pt panel inner width")
    func macAboutViewLinkRowsFitPanelWidth() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let source = try String(contentsOf: repoRoot.appending(path: "App/Views/AboutView.swift"), encoding: .utf8)
        let hstackRegex = try NSRegularExpression(pattern: #"HStack\(spacing:\s*(\d+)\)\s*\{([^}]*)\}"#, options: [.dotMatchesLineSeparators])
        let linkRegex = try NSRegularExpression(pattern: #"Link\("([^"]+)""#)
        let fullRange = NSRange(source.startIndex..<source.endIndex, in: source)
        let hstacks = hstackRegex.matches(in: source, range: fullRange)
        #expect(!hstacks.isEmpty, "Expected at least one link HStack in AboutView.swift")

        let font = NSFont.systemFont(ofSize: 11)
        let innerPanelWidth: CGFloat = 360 - (24 * 2) // 312pt usable width inside .padding(24)
        var foundLinkRows = 0
        for match in hstacks {
            guard let spacingRange = Range(match.range(at: 1), in: source),
                  let bodyRange = Range(match.range(at: 2), in: source),
                  let spacing = Double(source[spacingRange]) else { continue }
            let body = String(source[bodyRange])
            let linkMatches = linkRegex.matches(in: body, range: NSRange(body.startIndex..<body.endIndex, in: body))
            let titles = linkMatches.compactMap { m -> String? in
                guard let r = Range(m.range(at: 1), in: body) else { return nil }
                return String(body[r])
            }
            guard !titles.isEmpty else { continue }
            foundLinkRows += 1
            let textWidth = titles.reduce(CGFloat(0)) { acc, title in
                acc + (title as NSString).size(withAttributes: [.font: font]).width
            }
            let totalWidth = textWidth + CGFloat(max(0, titles.count - 1)) * CGFloat(spacing)
            #expect(totalWidth <= innerPanelWidth, "AboutView link row \(titles) measures \(totalWidth)pt, exceeding \(innerPanelWidth)pt")
        }
        #expect(foundLinkRows >= 1)
    }
    #endif
}

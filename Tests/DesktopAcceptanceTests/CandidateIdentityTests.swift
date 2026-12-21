import Foundation
import Testing
@testable import DesktopAcceptance

struct CandidateIdentityTests {
    @Test func chromeCloneRequiresSameChildAndInstalledCode() {
        let pinned = ChromeIdentity(pid: 12, started: 55, codeHash: Data([1]))
        func clone(_ pid: pid_t = 12, _ start: UInt64 = 55, _ code: UInt8 = 1) -> CandidateIdentity {
            CandidateIdentity(pid: pid, started: start, executable: "/clone/Google Chrome", codeHash: Data([code]))
        }
        #expect(pinned.matches(clone()))
        #expect(!pinned.matches(clone(13)))
        #expect(!pinned.matches(clone(12, 56)))
        #expect(!pinned.matches(clone(12, 55, 2)))
    }

    @Test func rejectsOldActivationReplacedImageAndReusedPID() throws {
        func candidate(_ pid: pid_t = 12, _ start: UInt64 = 55, _ image: UInt8 = 1) -> CandidateIdentity {
            CandidateIdentity(pid: pid, started: start, executable: "same-path", codeHash: Data([image]))
        }
        let expected = candidate()
        try expected.verify(expected: expected, windowOwner: 12)
        for other in [candidate(11), candidate(12, 51), candidate(12, 55, 2)] {
            #expect(throws: AcceptanceFailure.self) { try other.verify(expected: expected, windowOwner: 12) }
        }
        #expect(throws: AcceptanceFailure.self) { try expected.verify(expected: expected, windowOwner: 9) }
        #expect(throws: AcceptanceFailure.self) { try expected.verify(expected: expected, windowOwner: nil) }
    }

    @Test func summaryBindsPathAndDedicatedIdentity() throws {
        let root = URL(fileURLWithPath: "/fixture")
        let app = "/fixture/xcode-build/DerivedData/Build/Products/Debug/VoidDisplay.app"
        let digest = String(repeating: "c", count: 64)
        func build(_ path: String, bundle: String = "com.developerchen.voiddisplay.acceptance") -> SignedBuild {
            SignedBuild(status: "passed", bundleIdentifier: bundle, teamIdentifier: "TEAM",
                        signingAuthority: "Apple Development: test", appPath: path,
                        displayHostPath: path + "/Contents/MacOS/VoidDisplayHost",
                        sourceFingerprint: digest, appSha256: digest, hostSha256: digest)
        }
        try build(app).validate(root: root, team: "TEAM")
        #expect(throws: AcceptanceFailure.self) { try build(app).validate(root: root, team: "WRONG") }
        #expect(throws: AcceptanceFailure.self) { try build(app + "2").validate(root: root, team: "TEAM") }
        #expect(throws: AcceptanceFailure.self) {
            try build(app, bundle: "com.developerchen.voiddisplay").validate(root: root, team: "TEAM")
        }
    }

    @Test @MainActor func aBrokenListenerProbeCannotConfirmRelease() async throws {
        #expect(try await runCheck("/usr/bin/true", []))
        #expect(try await !runCheck("/usr/bin/false", []))
        for command in ["exit 9", "kill -TERM $$"] {
            await #expect(throws: AcceptanceFailure.self) {
                try await runCheck("/bin/sh", ["-c", command])
            }
        }
    }

    @Test func processAgeAndExecutableNameCannotProveWebDriverOwnership() throws {
        let test = try #require(ProcessImage.read(getpid()))
        #expect(!test.matchesWebDriver(launchedAt: test.started))
        #expect(!test.matchesWebDriver(launchedAt: test.started + 1))
        let other = ProcessImage(pid: getpid(), started: test.started, executable: "/tmp/com.apple.WebDriver.HTTPService")
        #expect(!other.matchesWebDriver(launchedAt: test.started))
    }

    @Test func rejectsEventsFromPreviousLaunch() throws {
        let event = LaunchEvent(nonce: "new", kind: "ready", pid: 10, permission: true,
                                displayID: nil, url: nil, request: nil)
        try event.validate(nonce: "new", pid: 10)
        #expect(throws: AcceptanceFailure.self) { try event.validate(nonce: "old", pid: 10) }
        #expect(throws: AcceptanceFailure.self) { try event.validate(nonce: "new", pid: 11) }
    }

    @Test func onlyExplicitlyAttributedSystemConsentIsBlocked() {
        #expect(CaptureConsent.matches("Allow VoidDisplay to access your screen?", ownSheet: false))
        #expect(CaptureConsent.matches("屏幕录制", ownSheet: true))
        #expect(!CaptureConsent.matches("Allow Other to access your screen?", ownSheet: false))
        #expect(!CaptureConsent.matches("VoidDisplay failed to load", ownSheet: true))
    }

    @Test func candidateDoesNotInheritReferenceObservations() throws {
        var report = AcceptanceReport(stage: .media)
        report.entered = true
        report.observations = ["safari_canvas_verified"]
        report.receiver = "Safari"
        report.finishMediaSession("reference")
        report.beginMediaSession()
        #expect(!report.entered && report.cleanup == nil && report.receiver == nil)
        #expect(report.observations.isEmpty)
        report.observations = ["capture_blocked_before_test"]
        report.finishMediaSession("candidate", failure: AcceptanceFailure(.blocked, "screen_capture_denied"))
        #expect(report.mediaSessions.map(\.appSha256) == ["reference", "candidate"])
        #expect(report.mediaSessions.first?.observations == ["safari_canvas_verified"])
        #expect(report.mediaSessions.last?.reason == "screen_capture_denied")
        #expect(report.observations == ["capture_blocked_before_test"])
    }

    @Test func summaryAndReportUseTheShellSchema() throws {
        let digest = String(repeating: "d", count: 64)
        let raw = """
        {"status":"passed","bundle_identifier":"app","team_identifier":"team","signing_authority":"identity",
         "app_path":"app","display_host_path":"host","source_fingerprint":"source",
         "app_sha256":"\(digest)","host_sha256":"\(digest)"}
        """
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let build = try decoder.decode(SignedBuild.self, from: Data(raw.utf8))
        #expect(build.appSha256 == digest)
        #expect(build.hostSha256 == digest)
        var report = AcceptanceReport(stage: .sharing)
        report.appSha256 = build.appSha256
        report.sourceFingerprint = build.sourceFingerprint
        report.fail(NSError(domain: "test", code: 1, userInfo: [NSLocalizedDescriptionKey: "secret"]))
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        let data = try encoder.encode(report)
        let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(json["app_sha256"] as? String == digest)
        #expect(json["source_fingerprint"] as? String == "source")
        #expect(json["status"] as? String == "unknown")
        #expect(!String(decoding: data, as: UTF8.self).contains("secret"))
    }
}

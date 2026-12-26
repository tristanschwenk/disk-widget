import Foundation
import Testing
@testable import DiskWidgetCore

@Suite struct UpdateCheckTests {
    @Test func parsesTagAndURL() throws {
        let json = #"{"tag_name":"v1.4.0","html_url":"https://github.com/tristanschwenk/disk-widget/releases/tag/v1.4.0","draft":false}"#
        let r = try parseLatestRelease(Data(json.utf8))
        #expect(r.version == "1.4.0")
        #expect(r.url.absoluteString == "https://github.com/tristanschwenk/disk-widget/releases/tag/v1.4.0")
    }

    @Test func missingFieldsThrow() {
        #expect(throws: UpdateCheckError.badResponse) { try parseLatestRelease(Data(#"{"tag_name":"v1.4.0"}"#.utf8)) }
        #expect(throws: UpdateCheckError.badResponse) { try parseLatestRelease(Data("not json".utf8)) }
    }

    @Test func comparesVersionsNumerically() {
        #expect(isNewer("1.4.0", than: "1.3.0"))
        #expect(isNewer("v1.10.0", than: "1.9.0"))
        #expect(isNewer("2.0", than: "1.9.9"))
        #expect(!isNewer("1.3", than: "1.3.0"))
        #expect(!isNewer("1.3.0", than: "1.3.1"))
        #expect(!isNewer("1.4.0", than: "dev"))
        #expect(!isNewer("latest", than: "1.3.0"))
    }

    @Test func returnsReleaseOnlyWhenNewer() async throws {
        let json = Data(#"{"tag_name":"v1.4.0","html_url":"https://example.com/r"}"#.utf8)
        #expect(try await checkForUpdate(current: "1.3.0") { (json, 200) }?.version == "1.4.0")
        #expect(try await checkForUpdate(current: "1.4.0") { (json, 200) } == nil)
    }

    @Test func nonOKStatusThrows() async {
        await #expect(throws: UpdateCheckError.badStatus(403)) {
            try await checkForUpdate(current: "1.3.0") { (Data(), 403) }
        }
    }

    @Test func checkIsDueAfterOneDay() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        #expect(updateCheckDue(enabled: true, lastCheck: nil, now: now))
        #expect(!updateCheckDue(enabled: true, lastCheck: now.addingTimeInterval(-3_600), now: now))
        #expect(updateCheckDue(enabled: true, lastCheck: now.addingTimeInterval(-86_400), now: now))
        #expect(!updateCheckDue(enabled: false, lastCheck: nil, now: now))
    }

    @Test func failedCheckRetriesAfterOneHourNotEveryTick() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let old = now.addingTimeInterval(-2 * 86_400)
        #expect(!updateCheckDue(enabled: true, lastCheck: old, lastFailure: now.addingTimeInterval(-30), now: now))
        #expect(!updateCheckDue(enabled: true, lastCheck: nil, lastFailure: now.addingTimeInterval(-3_599), now: now))
        #expect(updateCheckDue(enabled: true, lastCheck: old, lastFailure: now.addingTimeInterval(-3_600), now: now))
    }

    @Test func launchChecksEvenWithinTheDay() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let recent = now.addingTimeInterval(-3_600)
        #expect(updateCheckDue(enabled: true, lastCheck: recent, now: now, atLaunch: true))
        #expect(!updateCheckDue(enabled: false, lastCheck: recent, now: now, atLaunch: true))
    }
}

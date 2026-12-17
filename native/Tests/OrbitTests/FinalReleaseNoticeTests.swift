import AppKit
import BrowserCore
import Testing
@testable import Orbit

@MainActor
struct FinalReleaseNoticeTests {
    @Test("The notice reaches both channels but never an unrelated build or temporary session")
    func admission() {
        for version in ["0.81.0", "0.81.0-nightly.1"] {
            let info = ["CFBundleIdentifier": ProductIdentity.bundleIdentifier, "CFBundleShortVersionString": version]
            #expect(FinalReleaseNotice.admitted(info: info, arguments: [], synthetic: false))
            for argument in ["--ephemeral", "--session-file"] {
                #expect(!FinalReleaseNotice.admitted(info: info, arguments: [argument], synthetic: false))
            }
            #expect(!FinalReleaseNotice.admitted(info: info, arguments: [], synthetic: true))
        }
        #expect(!FinalReleaseNotice.admitted(info: ["CFBundleShortVersionString": "0.81.0"], arguments: [], synthetic: false))
        #expect(!FinalReleaseNotice.admitted(info: ["CFBundleIdentifier": ProductIdentity.bundleIdentifier,
            "CFBundleShortVersionString": "development"], arguments: [], synthetic: false))
        #expect(FinalReleaseNotice.admitted(info: [:], arguments: ["--show-final-notice"], synthetic: true))
    }

    @Test("Only deliberate choices persist across launches and only project buttons open a site")
    func choices() throws {
        for (response, expected) in [(NSApplication.ModalResponse.alertFirstButtonReturn, nil as String?),
                                      (.alertSecondButtonReturn, "https://crabrowser.app/"),
                                      (.alertThirdButtonReturn, "https://ardia.dev/")] {
            let domain = "orbit.test.final-notice.\(UUID())"
            let defaults = try #require(UserDefaults(suiteName: domain))
            defer { defaults.removePersistentDomain(forName: domain) }
            let notice = FinalReleaseNotice(defaults: defaults)
            #expect(notice.acknowledge(.abort) == nil)
            #expect(!notice.acknowledged)
            #expect(notice.acknowledge(response)?.absoluteString == expected)
            #expect(FinalReleaseNotice(defaults: defaults).acknowledged)
        }
    }

    @Test("The default action closes the announcement without leaving Circa")
    func content() {
        let alert = FinalReleaseNotice.alert()
        #expect(alert.buttons.map(\.title) == [uiText("Close"), uiText("Visit Cra"), uiText("Visit Ardia")])
        #expect(alert.informativeText.contains("Cra"))
        #expect(alert.informativeText.contains("Ardia"))
    }
}

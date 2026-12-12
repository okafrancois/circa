import AppKit
import BrowserCore
import BrowserShell
import SwiftUI

struct BrowserSettingsAbout: View {
    @ObservedObject var updater: OrbitUpdater
    @Environment(\.colorScheme) private var colorScheme
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                SettingsPaneIcon(section: .about).frame(width: 22, height: 22)
                Text(uiText("About Circa")).font(.system(size: 21, weight: .semibold))
            }
            VStack(spacing: 4) {
                if let mark = OrbitInterfaceMark.welcome(for: colorScheme == .dark ? .darkAqua : .aqua) {
                    Image(nsImage: mark).resizable().scaledToFit().frame(width: 62, height: 62).accessibilityHidden(true)
                }
                Text(ProductIdentity.displayName).font(.system(size: 30, weight: .semibold))
                Text(version).font(.caption).foregroundStyle(.secondary).textSelection(.enabled).padding(.bottom, 8)
                HStack(spacing: 10) {
                    Group {
                        if updater.canCheckForUpdates { updateButton.keyboardShortcut(.defaultAction) }
                        else { updateButton.disabled(true) }
                    }
                    Button(uiText("Copy Version")) {
                        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(version, forType: .string)
                    }.buttonStyle(.bordered).accessibilityIdentifier("settings-copy-version").settingsSearchItem(uiText("Copy Version"), section: .about, id: "settings-copy-version")
                }
            }
            .frame(maxWidth: .infinity).padding(.top, 6).padding(.bottom, 12)
            .background(OrbitSettingsStyle.panel, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(OrbitSettingsStyle.border, lineWidth: 1))
            Text(uiText("Free and open source, MIT license. Built with Swift, AppKit and Chromium."))
                .font(Font(BrandFonts.ui(10.5))).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity, alignment: .leading).accessibilityElement(children: .contain).accessibilityIdentifier("settings-about-orbit")
    }
    private var updateButton: some View {
        Button(uiText("Check for Updates…")) { updater.checkForUpdates() }
            .buttonStyle(.borderedProminent)
            .accessibilityIdentifier("settings-check-updates").settingsSearchItem(uiText("Check for Updates…"), section: .about, id: "settings-check-updates")
    }
    private var version: String { Self.versionDescription(info: Bundle.main.infoDictionary ?? [:]) }

    static func versionDescription(info: [String: Any]) -> String {
        let version = info["CFBundleShortVersionString"] as? String ?? uiText("Development build")
        let build = info["CFBundleVersion"] as? String ?? uiText("Development build")
        let app = uiFormat("Version %@ (%@)", version, build)
        guard let chromium = info["OrbitChromiumVersion"] as? String, !chromium.isEmpty else { return app }
        return app + " · " + uiFormat("Chromium %@", chromium)
    }
}

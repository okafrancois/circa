import AppKit
import SwiftUI
import Testing
@testable import Orbit

extension NativeWebKitTests {
@Suite("Secondary Orbit control contrast", .serialized)
@MainActor
struct OrbitSecondaryContrastTests {
    private struct RGB {
        let red: Double, green: Double, blue: Double, alpha: Double
        func over(_ background: RGB) -> RGB {
            .init(red: red * alpha + background.red * (1 - alpha),
                  green: green * alpha + background.green * (1 - alpha),
                  blue: blue * alpha + background.blue * (1 - alpha), alpha: 1)
        }
        var luminance: Double {
            func linear(_ value: Double) -> Double { value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4) }
            return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
        }
        func contrast(_ other: RGB) -> Double {
            (max(luminance, other.luminance) + 0.05) / (min(luminance, other.luminance) + 0.05)
        }
    }

    private func rgb(_ color: NSColor) throws -> RGB {
        let resolved = try #require(color.usingColorSpace(.sRGB))
        return .init(red: resolved.redComponent, green: resolved.greenComponent,
                     blue: resolved.blueComponent, alpha: resolved.alphaComponent)
    }

    @Test("Settings labels remain legible on regular and selected backgrounds")
    func secondaryTokens() throws {
        for name in [NSAppearance.Name.aqua, .darkAqua] {
            let appearance = try #require(NSAppearance(named: name))
            var outcome: Result<Void, Error> = .success(())
            appearance.performAsCurrentDrawingAppearance {
                outcome = Result {
                    let surface = try rgb(NSColor(OrbitSettingsStyle.background))
                    let foreground = try rgb(NSColor(OrbitSettingsStyle.foreground))
                    let selected = try rgb(OrbitSettingsStyle.selectionColor).over(surface)
                    #expect(foreground.contrast(surface) >= 7)
                    #expect(foreground.contrast(selected) >= 4.5)
                }
            }
            try outcome.get()
        }
    }
}
}

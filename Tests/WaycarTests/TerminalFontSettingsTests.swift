import Foundation
import Observation
import SwiftUI
import Testing
import UIKit
import Vision

@testable import Waycar

@MainActor
@Suite("Terminal font settings")
struct TerminalFontSettingsTests {
    private func makeDefaults() throws -> (UserDefaults, cleanup: () -> Void) {
        let suiteName = "hm-fonts-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        return (defaults, { defaults.removePersistentDomain(forName: suiteName) })
    }

    @Test func bundledFacesRegisterUnderTheNamesGhosttyLooksUp() {
        // ghostty resolves `font-family` through CoreText by family name, so a
        // face that registers under a different name than the option claims
        // would silently render as something else.
        let families = TerminalFontCatalog.registerBundledFonts()

        #expect(families.contains("JetBrains Mono"))
        #expect(families.contains("IBM Plex Mono"))
    }

    @Test func everyOfferedOptionResolves() throws {
        let (defaults, cleanup) = try makeDefaults()
        defer { cleanup() }

        let settings = TerminalFontSettings(defaults: defaults)

        #expect(settings.availableOptions.contains(.system))
        #expect(settings.availableOptions == TerminalFontOption.allCases)
        #expect(settings.selection == .system)
        #expect(settings.familyName == nil)
    }

    @Test func selectionPersists() throws {
        let (defaults, cleanup) = try makeDefaults()
        defer { cleanup() }

        let settings = TerminalFontSettings(defaults: defaults)
        settings.select(.jetBrainsMono)

        #expect(settings.familyName == "JetBrains Mono")
        #expect(TerminalFontSettings(defaults: defaults).selection == .jetBrainsMono)
    }

    @Test func aStoredFontThatCannotBeResolvedFallsBackToTheSystem() throws {
        let (defaults, cleanup) = try makeDefaults()
        defer { cleanup() }
        defaults.set("jetbrains-mono", forKey: "terminal-font-family")

        // An empty bundle registers nothing, standing in for a face that
        // failed to load. The stored choice must not be honoured blind.
        let settings = TerminalFontSettings(defaults: defaults, bundle: Bundle(for: EmptyMarker.self))

        #expect(settings.availableOptions == [.system])
        #expect(settings.selection == .system)
    }
}

private final class EmptyMarker {}

@Suite("Terminal theme swatch")
struct TerminalThemeSwatchTests {
    @Test func hexParsingHandlesBothCatalogSpellings() throws {
        #expect(Color(hex: "#1e1e2e") != nil)
        #expect(Color(hex: "1e1e2e") != nil)
        #expect(Color(hex: "nope") == nil)
        #expect(Color(hex: "#12345") == nil)
    }

    @Test func pairedThemesDrawTheHalfThatIsInForce() {
        // The swatch answers "what will my terminal look like if I pick this",
        // and the current appearance is half of that answer.
        let dark = TerminalThemeOption.solarized.palette(for: .dark)
        let light = TerminalThemeOption.solarized.palette(for: .light)

        #expect(dark.background != light.background)
    }

    @Test func everyThemeYieldsADrawablePalette() {
        for option in TerminalThemeOption.allCases {
            for scheme in [ColorScheme.light, .dark] {
                let palette = option.palette(for: scheme)
                // No crash and no default-constructed nonsense: the accent and
                // success bars must come out as real colours.
                #expect(palette.accent != palette.background)
            }
        }
    }
}

/// Both controls use ConsoleBarMenu's drawn-label/clear-target pattern. Read
/// the pixels, not the accessibility value: a Menu can announce a value even
/// when Liquid Glass has hidden its label during the closing animation.
@MainActor
@Suite("Menu selection labels", .serialized)
struct MenuSelectionLabelTests {
    @Test func workspaceSelectionStaysDrawnOutsideTheMenuLabel() async throws {
        let selection = WorkspaceSelection()
        let controller = UIHostingController(rootView: WorkspaceHarness(selection: selection))
        let window = try await makeTestWindow(
            frame: CGRect(x: 0, y: 0, width: 520, height: 260), rootViewController: controller)
        defer { window.isHidden = true }
        try await waitUntil { try Self.renderedText(in: window).contains("Orchid") }

        for title in ["Willow", "Orchid"] {
            selection.id = title
            try await Self.expectAccessibleSelection(title, label: "Workspace", in: window)
            #expect(Self.menuButtons(in: controller.view).count == 1)
            #expect(try #require(Self.menuButtons(in: controller.view).first).isEnabled)
            try await Self.expectDrawnSelection(title, in: window)
        }
    }

    @Test func fontSelectionStaysDrawnOutsideTheMenuLabel() async throws {
        let suiteName = "menu-label-fonts-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let fonts = TerminalFontSettings(defaults: defaults)
        let controller = UIHostingController(rootView:
            TerminalAppearancePane(
                themes: TerminalThemeSettings(defaults: defaults),
                zoom: TerminalZoomSettings(defaults: defaults), fonts: fonts)
                .frame(height: 80, alignment: .top)
                .clipped())
        let window = try await makeTestWindow(
            frame: CGRect(x: 0, y: 0, width: 520, height: 260), rootViewController: controller)
        defer { window.isHidden = true }
        try await waitUntil { try Self.renderedText(in: window).contains("System") }

        for option in [TerminalFontOption.jetBrainsMono, .ibmPlexMono, .system] {
            fonts.select(option)
            try await Self.expectAccessibleSelection(option.title, label: "Terminal font", in: window)
            try await Self.expectDrawnSelection(option.title, in: window)
        }
    }

    @Observable
    fileprivate final class WorkspaceSelection {
        var id = "Orchid"
    }

    private struct WorkspaceHarness: View {
        let selection: WorkspaceSelection

        var body: some View {
            StartWorkspacePicker(
                workspaces: ["Orchid", "Willow"].map { ConsoleWorkspace(id: $0, label: $0) },
                selectedWorkspaceID: selection.id, newDirectory: nil,
                isNewWorkspaceSelected: false, canBrowse: true,
                onSelect: { selection.id = $0 }, onSelectNewWorkspace: {}, onNewWorkspace: {})
                .padding(20)
        }
    }

    private static func menuButtons(in root: UIView) -> [UIButton] {
        (root as? UIButton).map { [$0] } ?? root.subviews.flatMap { menuButtons(in: $0) }
    }

    private static func expectAccessibleSelection(
        _ title: String, label: String, in window: UIWindow
    ) async throws {
        try await waitUntil {
            let elements = accessibilityElements(in: window).filter { $0.accessibilityLabel == label }
            return elements.count == 1 && elements.first?.accessibilityValue == title
        }
    }

    /// SwiftUI vends virtual accessibility elements; the native menu button
    /// itself does not hold its label, value or identifier in a hosted view.
    private static func accessibilityElements(in root: NSObject) -> [NSObject] {
        var visited = Set<ObjectIdentifier>()
        var result: [NSObject] = []
        func visit(_ node: NSObject) {
            guard visited.insert(ObjectIdentifier(node)).inserted else { return }
            result.append(node)
            for case let child as NSObject in node.accessibilityElements ?? [] { visit(child) }
            let count = node.accessibilityElementCount()
            if count > 0, count != NSNotFound {
                for index in 0..<count {
                    if let child = node.accessibilityElement(at: index) as? NSObject { visit(child) }
                }
            }
            if let view = node as? UIView { view.subviews.forEach { visit($0) } }
        }
        visit(root)
        return result
    }

    private static func expectDrawnSelection(_ title: String, in window: UIWindow) async throws {
        try await waitUntil { try renderedText(in: window).contains(title) }
        let button = try #require(menuButtons(in: window).first)
        // Model the part of the menu morph that hides the native button's
        // label. The selected text must not belong to that native label.
        button.isHidden = true
        defer { button.isHidden = false }
        let image = render(window)
        Attachment.record(image, named: "selected-\(title)", as: .png)
        let text = try renderedText(in: image)
        #expect(text.contains(title), "selected \(title) was not drawn: \(text)")
    }

    private static func renderedText(in window: UIWindow) throws -> String {
        try renderedText(in: render(window))
    }

    private static func render(_ window: UIWindow) -> UIImage {
        window.layoutIfNeeded()
        return UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
    }

    private static func renderedText(in image: UIImage) throws -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        try VNImageRequestHandler(cgImage: #require(image.cgImage)).perform([request])
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
            .joined(separator: " ")
    }
}

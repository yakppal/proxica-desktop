import XCTest
@testable import ProxicaCore

final class ClaudeThemeTests: XCTestCase {
    /// 3024 Day: light background, dark text, and a gray selection that is
    /// too dark for its text (about 3.8:1).
    private let day = TerminalTheme.parse("""
        background = #f7f7f7
        foreground = #4a4543
        selection-background = #a5a2a2
        selection-foreground = #4a4543
        """)

    func testLightThemeUsesLightBaseAndTerminalText() throws {
        let doc = ClaudeTheme.document(for: day, name: "Proxica · 3024 Day")
        XCTAssertEqual(doc["base"] as? String, "light")
        XCTAssertEqual(doc["name"] as? String, "Proxica · 3024 Day")
        let overrides = try XCTUnwrap(doc["overrides"] as? [String: String])
        XCTAssertEqual(overrides["text"], "#4a4543")
        XCTAssertNotNil(overrides["selectionBg"])
    }

    func testSelectionIsMadeReadable() throws {
        XCTAssertLessThan(try XCTUnwrap(TerminalTheme.contrast("#4a4543", "#a5a2a2")), 4.5)
        let sel = ClaudeTheme.selection(for: day)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(TerminalTheme.contrast(day.foreground, sel)), 4.5)
        // Still visible against the background.
        XCTAssertNotEqual(sel, day.background)
        XCTAssertGreaterThan(try XCTUnwrap(TerminalTheme.contrast(day.background, sel)), 1.2)
    }

    func testReadableSelectionIsKept() {
        var t = day
        t.selection = "#d0d0d0"
        XCTAssertEqual(ClaudeTheme.selection(for: t), "#d0d0d0")
    }

    func testDarkThemeUsesDarkBase() {
        let dark = TerminalTheme.parse("background = #1e1e2e\nforeground = #cdd6f4\nselection-background = #585b70")
        XCTAssertEqual(ClaudeTheme.document(for: dark, name: "x")["base"] as? String, "dark")
        XCTAssertGreaterThanOrEqual(TerminalTheme.contrast(dark.foreground, ClaudeTheme.selection(for: dark)) ?? 0, 4.5)
    }

    func testNoThemeKeepsDarkPreset() {
        let doc = ClaudeTheme.document(for: nil, name: "x")
        XCTAssertEqual(doc["base"] as? String, "dark")
        XCTAssertNil(doc["overrides"])
    }

    func testFileIsStableJSON() throws {
        let a = ClaudeTheme.fileData(for: day, name: "n")
        XCTAssertEqual(a, ClaudeTheme.fileData(for: day, name: "n"))
        XCTAssertNotNil(try JSONSerialization.jsonObject(with: a) as? [String: Any])
    }

    func testSlugAndSettings() {
        let s = ClaudeTheme.slug(folder: "/Users/me/app")
        XCTAssertEqual(s, ClaudeTheme.slug(folder: "/Users/me/app"))
        XCTAssertNotEqual(s, ClaudeTheme.slug(folder: "/Users/me/other"))
        XCTAssertTrue(s.hasPrefix("proxica-"))
        XCTAssertEqual(ClaudeTheme.settingsJSON(slug: "proxica-abc"), #"{"theme":"custom:proxica-abc"}"#)
    }

    func testMix() {
        XCTAssertEqual(ClaudeTheme.mix("#000000", "#ffffff", 0.5), "#808080")
        XCTAssertEqual(ClaudeTheme.mix("red", "#ffffff", 0.5), "red")
    }
}

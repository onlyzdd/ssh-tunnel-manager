import AppKit
import XCTest

/// Clicks the real window on macOS and writes screenshots for the Actions artifact.
/// A missing control fails the test. It does not invent a pass.
final class InterfaceProbeTests: XCTestCase {
    private var app: XCUIApplication!
    private var shotDir: URL!
    private var notes: [String] = []

    override func setUpWithError() throws {
        continueAfterFailure = false
        let raw = ProcessInfo.processInfo.environment["UITEST_SCREENSHOT_DIR"] ?? ""
        if raw.isEmpty {
            let source = URL(fileURLWithPath: #filePath)
            let repo = source
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .deletingLastPathComponent()
            shotDir = repo.appendingPathComponent("ui-probe-screenshots", isDirectory: true)
        } else {
            shotDir = URL(fileURLWithPath: raw, isDirectory: true)
        }
        try FileManager.default.createDirectory(at: shotDir, withIntermediateDirectories: true)

        let wipe = Process()
        wipe.executableURL = URL(fileURLWithPath: "/usr/bin/defaults")
        wipe.arguments = ["delete", "io.github.0fuz.SSHTunnelManager"]
        try? wipe.run()
        wipe.waitUntilExit()

        app = XCUIApplication()
        app.launchEnvironment["SSH_TUNNEL_UI_PROBE"] = "1"
        app.launch()
    }

    override func tearDownWithError() throws {
        let text = notes.joined(separator: "\n") + "\n"
        try? text.write(to: shotDir.appendingPathComponent("observations.txt"), atomically: true, encoding: .utf8)
        app?.terminate()
    }

    func testLanguageAliasAndTheme() throws {
        let window = try requireWindow()
        // Sidebar list, not the Add Tunnel button in the middle of the detail pane.
        window.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: 0.25)).click()
        note("window frame \(window.frame) screenshots \(shotDir.path)")
        try writeHierarchy("hierarchy-launch.txt")

        try click(segment: "中文", in: "languagePicker")
        try expectStaticText("语言")
        try expectStaticText("主题")
        try expectButton(title: "添加隧道", identifier: "addTunnelButton")
        try save(window, "01-language-zh.png")

        try click(segment: "English", in: "languagePicker")
        try expectStaticText("Language")
        try expectStaticText("Theme")
        try expectButton(title: "Add Tunnel", identifier: "addTunnelButton")
        let english = try save(window, "02-language-en.png")

        let chinese = try Data(contentsOf: shotDir.appendingPathComponent("01-language-zh.png"))
        if chinese == english {
            try fail("Chinese and English screenshots are identical, so the language switch did not change the window")
        }

        try click(segment: "中文", in: "languagePicker")
        let add = try expectButton(title: "添加隧道", identifier: "addTunnelButton")
        add.click()

        try expectStaticText("SSH 别名")
        try expectStaticText("使用 ~/.ssh/config 中的别名（无需 -i 参数）")
        if app.staticTexts["身份文件（可选）"].exists {
            try fail("Host mode is showing the identity-file field. New tunnel did not stay on SSH Alias")
        }
        let alias = try element(titled: "SSH 别名", within: "modePicker")
        let host = firstExisting([
            resolvePicker("modePicker").radioButtons["主机"],
            resolvePicker("modePicker").buttons["主机"],
            app.radioButtons["主机"],
            app.buttons["主机"]
        ])
        note("SSH 别名 type=\(alias.elementType.rawValue) selected=\(alias.isSelected) value=\(String(describing: alias.value))")
        if let host, host.exists, isOn(host) {
            try fail("Host is the selected connection mode. New tunnel did not stay on SSH Alias. value=\(String(describing: host.value))")
        }
        try save(window, "03-new-tunnel-ssh-alias.png")

        try click(segment: "浅色", in: "themePicker")
        Thread.sleep(forTimeInterval: 0.8)
        let lightURL = try save(window, "04-theme-light.png")

        try click(segment: "深色", in: "themePicker")
        Thread.sleep(forTimeInterval: 0.8)
        let darkURL = try save(window, "05-theme-dark.png")

        let light = try meanLuminance(lightURL)
        let dark = try meanLuminance(darkURL)
        note(String(format: "luminance light=%.3f dark=%.3f", light, dark))
        if dark > light - 0.12 {
            try fail(String(format: "Dark screenshot is not clearly darker than light (light %.3f, dark %.3f). Theme did not change the window.", light, dark))
        }
    }

    // MARK: - Find and click

    private func requireWindow() throws -> XCUIElement {
        let titled = app.windows["SSH Tunnel Manager"]
        if titled.waitForExistence(timeout: 15) {
            return titled
        }
        let any = app.windows.firstMatch
        if any.waitForExistence(timeout: 5) {
            note("using untitled window \(any.identifier) \(any.label)")
            return any
        }
        try fail("No window appeared. The probe may still be an accessory menu-bar app.")
        return any
    }

    private func click(segment title: String, in pickerID: String) throws {
        let picker = resolvePicker(pickerID)
        let inside = firstExisting([
            picker.buttons[title],
            picker.radioButtons[title],
            picker.staticTexts[title]
        ])
        if let inside, inside.waitForExistence(timeout: 5) {
            clickOnScreen(inside)
            note("clicked \(title) inside \(pickerID)")
            return
        }
        let global = firstExisting([
            app.buttons[title],
            app.radioButtons[title],
            app.staticTexts[title]
        ])
        if let global, global.waitForExistence(timeout: 3) {
            clickOnScreen(global)
            note("clicked \(title) outside \(pickerID)")
            return
        }
        try fail("Could not click \"\(title)\" in \(pickerID). picker exists=\(picker.exists)")
    }

    private func resolvePicker(_ identifier: String) -> XCUIElement {
        let candidates = [
            app.segmentedControls[identifier],
            app.radioGroups[identifier],
            app.groups[identifier],
            app.otherElements[identifier]
        ]
        if let found = candidates.first(where: { $0.exists }) {
            return found
        }
        return app.descendants(matching: .any)[identifier]
    }

    private func expectStaticText(_ title: String) throws {
        let text = app.staticTexts[title]
        if text.waitForExistence(timeout: 8) {
            note("saw static text \(title)")
            return
        }
        try fail("Visible text \"\(title)\" did not appear")
    }

    private func expectButton(title: String, identifier: String) throws -> XCUIElement {
        let byID = app.buttons[identifier]
        if byID.waitForExistence(timeout: 8) {
            note("saw button id \(identifier) label \(byID.label)")
            return byID
        }
        let byTitle = app.buttons[title]
        if byTitle.waitForExistence(timeout: 2) {
            note("saw button title \(title)")
            return byTitle
        }
        try fail("Button \"\(title)\" (\(identifier)) did not appear")
        return byTitle
    }

    private func element(titled title: String, within pickerID: String) throws -> XCUIElement {
        let picker = resolvePicker(pickerID)
        if let found = firstExisting([picker.buttons[title], picker.radioButtons[title], picker.staticTexts[title]]),
           found.exists {
            return found
        }
        if let found = firstExisting([app.radioButtons[title], app.buttons[title], app.staticTexts[title]]),
           found.exists {
            return found
        }
        try fail("\"\(title)\" was not in \(pickerID)")
        return app.staticTexts[title]
    }

    private func clickOnScreen(_ element: XCUIElement) {
        if element.isHittable {
            element.click()
        } else {
            element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
        }
    }

    private func isOn(_ element: XCUIElement) -> Bool {
        if element.isSelected { return true }
        if let number = element.value as? Int { return number == 1 }
        if let text = element.value as? String { return text == "1" || text == "true" }
        return false
    }

    private func firstExisting(_ elements: [XCUIElement]) -> XCUIElement? {
        elements.first { $0.exists }
    }

    // MARK: - Evidence

    @discardableResult
    private func save(_ window: XCUIElement, _ name: String) throws -> URL {
        let url = shotDir.appendingPathComponent(name)
        let data = window.screenshot().pngRepresentation
        try data.write(to: url)
        note("wrote \(name) \(data.count) bytes")
        if data.count < 8_000 {
            try fail("\(name) is only \(data.count) bytes, so the window was not actually captured")
        }
        return url
    }

    private func meanLuminance(_ url: URL) throws -> Double {
        guard let image = NSImage(contentsOf: url),
              let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff) else {
            try fail("Could not decode \(url.lastPathComponent)")
            return 0
        }
        let width = rep.pixelsWide
        let height = rep.pixelsHigh
        let stepX = max(width / 40, 1)
        let stepY = max(height / 40, 1)
        var sum = 0.0
        var count = 0
        for y in stride(from: 0, to: height, by: stepY) {
            for x in stride(from: 0, to: width, by: stepX) {
                guard let color = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                sum += 0.2126 * color.redComponent + 0.7152 * color.greenComponent + 0.0722 * color.blueComponent
                count += 1
            }
        }
        if count == 0 {
            try fail("Could not sample pixels in \(url.lastPathComponent)")
            return 0
        }
        return sum / Double(count)
    }

    private func writeHierarchy(_ name: String) throws {
        let text = app.debugDescription
        try text.write(to: shotDir.appendingPathComponent(name), atomically: true, encoding: .utf8)
    }

    private func fail(_ message: String) throws -> Never {
        try? writeHierarchy("failure-hierarchy.txt")
        if app.windows.firstMatch.exists {
            let url = shotDir.appendingPathComponent("failure.png")
            try? app.windows.firstMatch.screenshot().pngRepresentation.write(to: url)
        }
        note("FAILED \(message)")
        XCTFail(message + "\n\n" + app.debugDescription)
        fatalError(message)
    }

    private func note(_ line: String) {
        notes.append(line)
        print("UI probe: \(line)")
    }
}

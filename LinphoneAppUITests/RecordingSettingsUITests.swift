import XCTest

final class RecordingSettingsUITests: XCTestCase {
    let app = XCUIApplication()

    private func start(french: Bool = false) {
        app.launchArguments = ["-AppleLanguages", french ? "(fr)" : "(en)", "-AppleLocale", french ? "fr_FR" : "en_US"]
        // Use the existing MDM test hook to provision a throwaway loopback account.
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <config xmlns="http://www.linphone.org/xsds/lpconfig.xsd">
          <section name="proxy_0">
            <entry name="reg_identity" overwrite="true">sip:qualification@127.0.0.1</entry>
            <entry name="reg_proxy" overwrite="true">&lt;sip:127.0.0.1:15060;transport=udp&gt;</entry>
            <entry name="reg_sendregister" overwrite="true">1</entry>
          </section>
          <section name="auth_info_0">
            <entry name="username" overwrite="true">qualification</entry>
            <entry name="domain" overwrite="true">127.0.0.1</entry>
            <entry name="passwd" overwrite="true">local-test-only</entry>
            <entry name="realm" overwrite="true">qualification.local</entry>
          </section>
        </config>
        """
        let data = try! JSONSerialization.data(withJSONObject: ["xmlConfig": xml])
        app.launchEnvironment["UITEST_MDM_CONFIG"] = String(decoding: data, as: UTF8.self)
        app.launch()
        for identifier in ["welcome_skip_button", "permissions_skip_button"] {
            let button = app.buttons[identifier]
            if button.waitForExistence(timeout: 5) { button.tap() }
        }
        // The Calls tab has no stable identifier in this build. Wait for the
        // actual menu used by this test and the observed Contacts tab.
        let menu = app.buttons["list"]
        let contacts = app.buttons["bottom_bar_contacts_button"]
        let system = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let deadline = Date().addingTimeInterval(30)
        while Date() < deadline && !(menu.exists && menu.isHittable && contacts.exists) {
            for prefix in ["Share All", "Allow", "Continue", "OK", "Tout partager", "Autoriser", "Continuer", "Partager"] {
                let button = system.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", prefix)).firstMatch
                if button.exists { button.tap(); break }
            }
            _ = menu.waitForExistence(timeout: 1)
        }
        XCTAssertTrue(menu.exists && menu.isHittable && contacts.exists, app.debugDescription)
    }

    private func visibleText(_ label: String, timeout: TimeInterval = 10) -> XCUIElement {
        let query = app.staticTexts.matching(NSPredicate(format: "label == %@", label))
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            if let element = query.allElementsBoundByIndex.first(where: { $0.exists && $0.isHittable }) {
                return element
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        } while Date() < deadline
        XCTFail("No visible text for \(label): \(app.debugDescription)")
        return query.firstMatch
    }

    private func openCallSettings(french: Bool = false) {
        let menu = app.buttons["list"]
        XCTAssertTrue(menu.waitForExistence(timeout: 10) && menu.isHittable, app.debugDescription)
        menu.tap()
        visibleText(french ? "Paramètres" : "Settings").tap()

        // The underlying Contacts screen still contains a Calls tab. The
        // settings accordion is the upper row, and its tap gesture is on
        // the full HStack rather than on the accessibility text.
        let deadline = Date().addingTimeInterval(10)
        let headers = app.staticTexts.matching(NSPredicate(format: "label == %@", french ? "Appels" : "Calls"))
        let frame = app.frame
        var opened = false
        repeat {
            if let header = headers.allElementsBoundByIndex.first(where: {
                $0.exists && $0.isHittable && $0.frame.midY < frame.minY + frame.height * 0.5
            }) {
                let arrow = app.images.matching(identifier: "caret-down").allElementsBoundByIndex.first(where: {
                    $0.exists && abs($0.frame.midY - header.frame.midY) < 20
                })
                if let arrow = arrow {
                    // Tap the actual disclosure row at its arrow, not the
                    // bottom tab or a potentially stale StaticText element.
                    let point = arrow.frame
                    app.coordinate(withNormalizedOffset: CGVector(
                        dx: (point.midX - frame.minX) / frame.width,
                        dy: (point.midY - frame.minY) / frame.height)).tap()
                } else {
                    header.tap()
                }
                opened = toggle(french ? "Enregistrement automatique des appels" : "Automatically start recording calls").waitForExistence(timeout: 3)
                if opened { break }
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        } while Date() < deadline
        XCTAssertTrue(opened, app.debugDescription)
    }

    private func toggle(_ text: String) -> XCUIElement {
        app.switches.matching(NSPredicate(format: "label CONTAINS[c] %@", text)).firstMatch
    }

    private func set(_ control: XCUIElement, to on: Bool) {
        XCTAssertTrue(control.waitForExistence(timeout: 10), app.debugDescription)
        if (control.value as? String) != (on ? "1" : "0") { control.tap() }
        XCTAssertEqual(control.value as? String, on ? "1" : "0")
    }

    private func saveAndClose() {
        let back = app.images["caret-left"].firstMatch
        if back.exists && back.isHittable { back.tap() }
        else { app.coordinate(withNormalizedOffset: CGVector(dx: 0.06, dy: 0.10)).tap() }
        let contacts = app.buttons["bottom_bar_contacts_button"]
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline {
            if contacts.exists && contacts.isHittable &&
                !toggle("Automatically start recording calls").exists { return }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
        XCTFail("Settings did not close after saving: \(app.debugDescription)")
    }

    private func openAdvancedCalls(french: Bool = false) {
        let title = french ? "Paramètres d'appels avancés" : "Advanced calls settings"
        let link = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", title))
        for _ in 0..<6 {
            if let row = link.allElementsBoundByIndex.first(where: { $0.exists && $0.isHittable }) {
                row.tap()
                XCTAssertTrue(toggle(french ? "Séparer les canaux audio" : "Separate audio channels").waitForExistence(timeout: 10), app.debugDescription)
                return
            }
            app.swipeUp()
        }
        XCTFail("Advanced calls settings not reachable: \(app.debugDescription)")
    }

    private func leaveAdvancedCalls(french: Bool = false) {
        let back = app.images.matching(identifier: "caret-left").allElementsBoundByIndex.first(where: { $0.exists && $0.isHittable })
        if let back = back { back.tap() }
        else { app.coordinate(withNormalizedOffset: CGVector(dx: 0.06, dy: 0.10)).tap() }
        let automatic = toggle(french ? "Enregistrement automatique des appels" : "Automatically start recording calls")
        for _ in 0..<5 {
            if automatic.exists && automatic.isHittable { return }
            app.swipeDown()
        }
        XCTAssertTrue(automatic.exists && automatic.isHittable, app.debugDescription)
    }

    private func assertStereoWrittenToDisk(_ expected: Bool, file: StaticString = #filePath, line: UInt = #line) throws {
        let group = "group.org.linphone.phone.msgNotification"
        let manager = FileManager.default
        let configPath = "Library/Preferences/linphone/linphonerc"
        var configURL = manager.containerURL(forSecurityApplicationGroupIdentifier: group)?
            .appendingPathComponent(configPath)

        #if targetEnvironment(simulator)
        if configURL.map({ manager.fileExists(atPath: $0.path) }) != true {
            // The UI test runner is a separate app without Linphone's group entitlement.
            let shared = ProcessInfo.processInfo.environment["SIMULATOR_SHARED_RESOURCES_DIRECTORY"]
            let home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
            let simulatorData = shared.map { URL(fileURLWithPath: $0, isDirectory: true) }
                ?? home.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            let groups = simulatorData.appendingPathComponent("Containers/Shared/AppGroup", isDirectory: true)
            let containers = try manager.contentsOfDirectory(at: groups, includingPropertiesForKeys: nil)
            let linphone = containers.first { container in
                let metadata = container.appendingPathComponent(".com.apple.mobile_container_manager.metadata.plist")
                guard let data = try? Data(contentsOf: metadata),
                      let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
                      let values = plist as? [String: Any] else { return false }
                return values["MCMMetadataIdentifier"] as? String == group
            }
            configURL = linphone?.appendingPathComponent(configPath)
        }
        #endif

        let url = try XCTUnwrap(configURL, "Linphone's on-disk configuration is not accessible", file: file, line: line)
        let contents = try String(contentsOf: url, encoding: .utf8)
        var section = ""
        var diskValue: String?
        for rawLine in contents.components(separatedBy: .newlines) {
            let entry = rawLine.trimmingCharacters(in: .whitespaces)
            if entry.hasPrefix("[") && entry.hasSuffix("]") {
                section = String(entry.dropFirst().dropLast())
            } else if section == "sound" {
                let fields = entry.split(separator: "=", maxSplits: 1)
                if fields.count == 2 && fields[0].trimmingCharacters(in: .whitespaces) == "recording_separate_channels" {
                    diskValue = fields[1].trimmingCharacters(in: .whitespaces)
                }
            }
        }
        XCTAssertEqual(diskValue, expected ? "1" : "0",
                       "Stereo preference was not written to linphonerc before forced termination",
                       file: file, line: line)
    }

    func testIndependentSettingAndPersistence() throws {
        continueAfterFailure = false
        start()
        openCallSettings()
        let automatic = toggle("Automatically start recording calls")
        set(automatic, to: false)
        openAdvancedCalls()
        let stereo = toggle("Separate audio channels")
        XCTAssertTrue(stereo.isEnabled)
        set(stereo, to: false)
        set(stereo, to: true)
        leaveAdvancedCalls()
        XCTAssertEqual(automatic.value as? String, "0")
        set(automatic, to: true)
        openAdvancedCalls()
        XCTAssertTrue(stereo.isEnabled)
        XCTAssertEqual(stereo.value as? String, "1")
        leaveAdvancedCalls()
        set(automatic, to: false)
        saveAndClose()
        // Allow the asynchronous Core preferences write to finish before a forced stop.
        Thread.sleep(forTimeInterval: 2)
        try assertStereoWrittenToDisk(true)
        app.terminate()
        start()
        openCallSettings()
        XCTAssertEqual(automatic.value as? String, "0")
        openAdvancedCalls()
        XCTAssertTrue(stereo.isEnabled)
        XCTAssertEqual(stereo.value as? String, "1")
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Separate audio channels independently enabled after restart"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        set(stereo, to: false)
        leaveAdvancedCalls()
        XCTAssertEqual(automatic.value as? String, "0")
        saveAndClose()
        // Allow the asynchronous Core preferences write to finish before a forced stop.
        Thread.sleep(forTimeInterval: 2)
        try assertStereoWrittenToDisk(false)
        app.terminate()
        start()
        openCallSettings()
        XCTAssertEqual(automatic.value as? String, "0")
        openAdvancedCalls()
        XCTAssertTrue(stereo.isEnabled)
        XCTAssertEqual(stereo.value as? String, "0")
        leaveAdvancedCalls()
        saveAndClose()
    }

    func testFrenchCompactLayout() {
        continueAfterFailure = false
        start(french: true)
        XCTAssertLessThanOrEqual(app.frame.width, 390, "Expected a compact iPhone portrait layout")
        openCallSettings(french: true)
        let automatic = toggle("Enregistrement automatique des appels")
        let stereo = toggle("Séparer les canaux audio")
        XCTAssertTrue(automatic.waitForExistence(timeout: 10), app.debugDescription)
        set(automatic, to: false)
        openAdvancedCalls(french: true)
        XCTAssertTrue(stereo.waitForExistence(timeout: 10), app.debugDescription)
        // The switch's label may combine the title and explanatory text.
        let explanation = "Votre voix à gauche, celle du correspondant à droite."
        let subtitle = app.staticTexts.matching(NSPredicate(format: "label == %@", explanation)).firstMatch
        for _ in 0..<4 {
            if stereo.isHittable && app.frame.contains(stereo.frame) { break }
            app.swipeUp()
        }
        XCTAssertTrue(stereo.isHittable && stereo.isEnabled, app.debugDescription)
        XCTAssertTrue(app.frame.contains(stereo.frame), "Switch extends outside the compact viewport: \(stereo.frame)")
        if subtitle.exists {
            XCTAssertTrue(subtitle.isHittable && app.frame.contains(subtitle.frame), "French explanation is outside the viewport")
        } else {
            XCTAssertTrue(stereo.label.contains(explanation), "Missing French explanatory label: \(stereo.label)")
        }
        set(stereo, to: true)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "French recording settings on compact iPhone"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }
}

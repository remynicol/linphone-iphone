import XCTest

final class RecordingSettingsUITests: XCTestCase {
    let app = XCUIApplication()

    private func start() {
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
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
        let calls = app.buttons["bottom_bar_calls_button"]
        let system = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let deadline = Date().addingTimeInterval(30)
        while Date() < deadline && !calls.exists {
            for prefix in ["Share All", "Allow", "Continue", "OK"] {
                let button = system.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", prefix)).firstMatch
                if button.exists { button.tap(); break }
            }
            _ = calls.waitForExistence(timeout: 1)
        }
        XCTAssertTrue(calls.exists, app.debugDescription)
    }

    private func openCallSettings() {
        let menu = app.buttons["list"]
        if menu.exists && menu.isHittable { menu.tap() }
        else { app.coordinate(withNormalizedOffset: CGVector(dx: 0.07, dy: 0.11)).tap() }
        let settings = app.staticTexts["Settings"].firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout: 10), app.debugDescription)
        settings.tap()
        let calls = app.staticTexts["Calls"].firstMatch
        XCTAssertTrue(calls.waitForExistence(timeout: 10), app.debugDescription)
        calls.tap()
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
        XCTAssertTrue(app.buttons["bottom_bar_calls_button"].waitForExistence(timeout: 10))
    }

    func testDependentSettingAndPersistence() {
        continueAfterFailure = false
        start()
        openCallSettings()
        let automatic = toggle("Automatically start recording calls")
        let stereo = toggle("Separate audio channels")
        set(automatic, to: false)
        XCTAssertTrue(stereo.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(stereo.isEnabled)
        set(automatic, to: true)
        XCTAssertTrue(stereo.isEnabled)
        set(stereo, to: true)
        set(automatic, to: false)
        XCTAssertFalse(stereo.isEnabled)
        XCTAssertEqual(stereo.value as? String, "1")
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Separate audio channels disabled while automatic recording is off"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        saveAndClose()
        app.terminate()
        start()
        openCallSettings()
        XCTAssertEqual(automatic.value as? String, "0")
        XCTAssertFalse(stereo.isEnabled)
        XCTAssertEqual(stereo.value as? String, "1")
        set(automatic, to: true)
        XCTAssertTrue(stereo.isEnabled)
        XCTAssertEqual(stereo.value as? String, "1")
        let enabled = XCTAttachment(screenshot: app.screenshot())
        enabled.name = "Separate audio channels enabled after restart"
        enabled.lifetime = .keepAlways
        add(enabled)
        saveAndClose()
    }
}

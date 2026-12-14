import Foundation
import XCTest
import linphone
import linphonesw
@testable import LinphoneApp

final class CallRecordingPreferencesTests: XCTestCase {
    func testSeparateChannelsDefaultOffAndPersistIndependentlyOfAutomaticRecording() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }

        let path = directory.appendingPathComponent("preferences.rc").path
        let factory = try XCTUnwrap(linphone_factory_get())
        let rawConfig = try XCTUnwrap(linphone_factory_create_config(factory, path))
        defer { linphone_config_unref(rawConfig) }

        let preferences = CorePreferences(config: Config.getSwiftObject(cObject: rawConfig))
        XCTAssertFalse(preferences.callRecordingSeparateChannels)
        preferences.automaticallyStartCallRecording = true
        preferences.callRecordingSeparateChannels = true
        XCTAssertTrue(preferences.automaticallyStartCallRecording)
        preferences.automaticallyStartCallRecording = false
        XCTAssertTrue(preferences.callRecordingSeparateChannels)
        XCTAssertEqual(linphone_config_sync(rawConfig), 0)

        let reloaded = try XCTUnwrap(linphone_factory_create_config(factory, path))
        defer { linphone_config_unref(reloaded) }
        XCTAssertEqual(linphone_config_get_int(reloaded, "sound", "recording_separate_channels", 0), 1)
        XCTAssertEqual(linphone_config_get_int(reloaded, "app", "auto_start_call_record", 1), 0)
    }
}

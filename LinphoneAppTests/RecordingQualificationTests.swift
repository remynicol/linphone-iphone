import XCTest
import Foundation
import linphone
import linphonesw
@testable import LinphoneApp

// Qualification-only tests. No external services or real SIP credentials.
final class RecordingQualificationTests: XCTestCase {
    private var directory: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("recording-qualification", isDirectory: true)
    }

    private func prepareDirectory() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    private func waitFor(_ cores: [OpaquePointer], seconds: TimeInterval, condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        repeat {
            cores.forEach { linphone_core_iterate($0) }
            if condition() { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        } while Date() < deadline
        return condition()
    }

    private func makeCore(_ name: String, separate: Bool = false) throws -> OpaquePointer {
        let factory = try XCTUnwrap(linphone_factory_get())
        let core = try XCTUnwrap(linphone_factory_create_core_3(
            factory, directory.appendingPathComponent("\(name).rc").path, nil, nil))
        let config = linphone_core_get_config(core)
        linphone_config_set_int(config, "sound", "recording_separate_channels", separate ? 1 : 0)
        linphone_config_set_int(config, "sip", "guess_hostname", 0)
        linphone_config_set_string(config, "storage", "uri", "null")
        linphone_core_set_auto_iterate_enabled(core, 0)
        linphone_core_set_push_notification_enabled(core, 0)
        linphone_core_enable_ipv6(core, 0)
        linphone_core_enable_video_capture(core, 0)
        linphone_core_enable_video_display(core, 0)
        linphone_core_set_audio_port(core, -1)
        linphone_core_set_record_aware_enabled(core, 0)
        let transports = try XCTUnwrap(linphone_factory_create_transports(factory))
        linphone_transports_set_udp_port(transports, -1)
        linphone_transports_set_tcp_port(transports, 0)
        linphone_transports_set_tls_port(transports, 0)
        let transportStatus = linphone_core_set_transports(core, transports)
        linphone_transports_unref(transports)
        XCTAssertEqual(transportStatus, 0)
        XCTAssertEqual(linphone_core_set_primary_contact(core, "sip:\(name)@127.0.0.1"), 0)
        XCTAssertEqual(linphone_core_start(core), 0)
        linphone_core_set_auto_iterate_enabled(core, 0)
        linphone_core_set_network_reachable(core, 1)
        return core
    }

    private func dispose(_ core: OpaquePointer) {
        linphone_core_terminate_all_calls(core)
        linphone_core_stop(core)
        linphone_core_unref(core)
    }

    func testAuthenticatedSIPRegistration() throws {
        try prepareDirectory()
        let core = try makeCore("registration")
        defer { dispose(core) }
        let factory = try XCTUnwrap(linphone_factory_get())
        let identity = try XCTUnwrap(linphone_factory_create_address(factory, "sip:qualification@127.0.0.1"))
        let server = try XCTUnwrap(linphone_factory_create_address(factory, "sip:127.0.0.1:15060;transport=udp"))
        defer {
            linphone_address_unref(identity)
            linphone_address_unref(server)
        }
        let params = try XCTUnwrap(linphone_core_create_account_params(core))
        defer { linphone_account_params_unref(params) }
        XCTAssertEqual(linphone_account_params_set_identity_address(params, identity), 0)
        XCTAssertEqual(linphone_account_params_set_server_address(params, server), 0)
        linphone_account_params_enable_register(params, 1)
        let auth = try XCTUnwrap(linphone_factory_create_auth_info(
            factory, "qualification", nil, "local-test-only", nil, "qualification.local", "127.0.0.1"))
        linphone_core_add_auth_info(core, auth)
        linphone_auth_info_unref(auth)
        let account = try XCTUnwrap(linphone_core_create_account(core, params))
        defer { linphone_account_unref(account) }
        XCTAssertEqual(linphone_core_add_account(core, account), 0)
        XCTAssertTrue(waitFor([core], seconds: 20) {
            Int(linphone_account_get_state(account).rawValue) == RegistrationState.Ok.rawValue
        }, "Local digest-authenticated REGISTER must reach Ok")
    }

    private func writeTone(_ frequency: Double, to url: URL) throws {
        // Canonical RIFF/WAVE PCM16, not an AVAudioFile-specific WAV variant.
        // Match the negotiated Opus clock and leave ample signal before/after recording.
        let rate: UInt32 = 48000
        let frames: UInt32 = rate * 30
        let payload = frames * 2
        var data = Data()
        data.reserveCapacity(Int(payload) + 44)
        func ascii(_ value: String) {
            data.append(contentsOf: value.utf8)
        }
        func littleEndian<T: FixedWidthInteger>(_ value: T) {
            var word = value.littleEndian
            withUnsafeBytes(of: &word) { data.append(contentsOf: $0) }
        }
        ascii("RIFF")
        littleEndian(UInt32(36) + payload)
        ascii("WAVE")
        ascii("fmt ")
        littleEndian(UInt32(16))
        littleEndian(UInt16(1)) // Linear PCM
        littleEndian(UInt16(1)) // Mono
        littleEndian(rate)
        littleEndian(rate * 2)
        littleEndian(UInt16(2))
        littleEndian(UInt16(16))
        ascii("data")
        littleEndian(payload)
        for index in 0..<Int(frames) {
            let value = Int16(8000 * sin(2 * Double.pi * frequency * Double(index) / Double(rate)))
            littleEndian(value)
        }
        XCTAssertEqual(data.count, Int(payload) + 44)
        try data.write(to: url, options: .atomic)
    }

    private func recordCall(separate: Bool, suffix: String) throws {
        try prepareDirectory()
        let mode = separate ? "stereo" : "mono"
        let tag = "\(mode)-\(suffix)"
        let local = try makeCore("local-\(tag)", separate: separate)
        defer { dispose(local) }
        let remote = try makeCore("remote-\(tag)")
        defer { dispose(remote) }
        let localTone = directory.appendingPathComponent("\(tag)-local-source.wav")
        let remoteTone = directory.appendingPathComponent("\(tag)-remote-source.wav")
        try writeTone(400, to: localTone)
        try writeTone(900, to: remoteTone)
        linphone_core_set_use_files(local, 1)
        linphone_core_set_use_files(remote, 1)
        linphone_core_set_play_file(local, localTone.path)
        linphone_core_set_play_file(remote, remoteTone.path)
        linphone_core_set_record_file(local, directory.appendingPathComponent("\(tag)-local-received.wav").path)
        linphone_core_set_record_file(remote, directory.appendingPathComponent("\(tag)-remote-received.wav").path)
        let transports = try XCTUnwrap(linphone_core_get_transports_used(remote))
        let port = linphone_transports_get_udp_port(transports)
        linphone_transports_unref(transports)
        XCTAssertGreaterThan(port, 0)
        let factory = try XCTUnwrap(linphone_factory_get())
        let destination = try XCTUnwrap(linphone_factory_create_address(factory, "sip:remote-\(tag)@127.0.0.1:\(port);transport=udp"))
        defer { linphone_address_unref(destination) }
        let params = try XCTUnwrap(linphone_core_create_call_params(local, nil))
        defer { linphone_call_params_unref(params) }
        linphone_call_params_enable_video(params, 0)
        let output = directory.appendingPathComponent("\(mode).\(suffix)")
        try? FileManager.default.removeItem(at: output)
        linphone_call_params_set_record_file(params, output.path)
        let outgoing = try XCTUnwrap(linphone_core_invite_address_with_params(local, destination, params))
        _ = linphone_call_ref(outgoing)
        defer { linphone_call_unref(outgoing) }
        let cores = [local, remote]
        guard waitFor(cores, seconds: 15, condition: {
            linphone_core_get_current_call(remote) != nil
        }) else { XCTFail("No incoming SIP call"); return }
        let incoming = try XCTUnwrap(linphone_core_get_current_call(remote))
        _ = linphone_call_ref(incoming)
        defer { linphone_call_unref(incoming) }
        let answer = try XCTUnwrap(linphone_core_create_call_params(remote, incoming))
        defer { linphone_call_params_unref(answer) }
        linphone_call_params_enable_video(answer, 0)
        XCTAssertEqual(linphone_call_accept_with_params(incoming, answer), 0)
        guard waitFor(cores, seconds: 15, condition: {
            Int(linphone_call_get_state(outgoing).rawValue) == Call.State.StreamsRunning.rawValue &&
            Int(linphone_call_get_state(incoming).rawValue) == Call.State.StreamsRunning.rawValue
        }) else { XCTFail("SIP call did not reach StreamsRunning"); return }
        // Allow RTP and the file player to stabilize before capturing eight seconds.
        _ = waitFor(cores, seconds: 1) { false }
        let swiftCall = Call.getSwiftObject(cObject: outgoing)
        XCTAssertFalse(swiftCall.isRecording, "Local recorder must initially be inactive")
        linphone_call_start_recording(outgoing)
        XCTAssertTrue(swiftCall.isRecording, "Swift Call.isRecording must report actual local activity")
        _ = waitFor(cores, seconds: 4) { false }
        linphone_call_start_recording(outgoing)
        XCTAssertTrue(swiftCall.isRecording, "Duplicate start must keep the existing recorder active")
        _ = waitFor(cores, seconds: 4) { false }
        linphone_call_stop_recording(outgoing)
        XCTAssertFalse(swiftCall.isRecording, "Explicit stop must clear local recorder state")
        XCTAssertEqual(linphone_call_terminate(outgoing), 0)
        XCTAssertTrue(waitFor(cores, seconds: 5) {
            linphone_core_get_calls_nb(local) == 0 && linphone_core_get_calls_nb(remote) == 0
        })
        let attributes = try FileManager.default.attributesOfItem(atPath: output.path)
        XCTAssertGreaterThan((attributes[.size] as? NSNumber)?.intValue ?? 0, 1000)
        let attachment = XCTAttachment(contentsOfFile: output)
        attachment.name = output.lastPathComponent
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testSeparateWAV() throws { try recordCall(separate: true, suffix: "wav") }
    func testDefaultWAV() throws { try recordCall(separate: false, suffix: "wav") }
    func testSeparateMKV() throws { try recordCall(separate: true, suffix: "mkv") }
    func testDefaultMKV() throws { try recordCall(separate: false, suffix: "mkv") }

    func testCorePreferencePersistence() throws {
        try prepareDirectory()
        let path = directory.appendingPathComponent("preferences.rc").path
        try? FileManager.default.removeItem(atPath: path)
        let factory = try XCTUnwrap(linphone_factory_get())
        let rawConfig = try XCTUnwrap(linphone_factory_create_config(factory, path))
        defer { linphone_config_unref(rawConfig) }
        let config = Config.getSwiftObject(cObject: rawConfig)
        let prefs = CorePreferences(config: config)
        XCTAssertFalse(prefs.callRecordingSeparateChannels)
        prefs.automaticallyStartCallRecording = true
        prefs.callRecordingSeparateChannels = true
        prefs.automaticallyStartCallRecording = false
        XCTAssertTrue(prefs.callRecordingSeparateChannels)
        XCTAssertEqual(linphone_config_get_int(rawConfig, "sound", "recording_separate_channels", 0), 1)
        XCTAssertEqual(linphone_config_sync(rawConfig), 0)
        let reloaded = try XCTUnwrap(linphone_factory_create_config(factory, path))
        defer { linphone_config_unref(reloaded) }
        XCTAssertEqual(linphone_config_get_int(reloaded, "sound", "recording_separate_channels", 0), 1)
        XCTAssertEqual(linphone_config_get_int(reloaded, "app", "auto_start_call_record", 1), 0)
    }
}

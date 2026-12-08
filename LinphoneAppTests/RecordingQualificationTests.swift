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

    // Hosted application test: the real app CoreContext owns the call-state listener.
    // Only the remote peer is a test-created C core. No explicit SDK startRecording
    // is used on the application side; all control goes through production code.
    private func onApplicationCore<T>(_ action: @escaping (Core) -> T) throws -> T {
        var result: T?
        CoreContext.shared.doOnCoreQueueCoreStarted(synchronous: true) { core in
            result = action(core)
        }
        return try XCTUnwrap(result, "Application core must be started")
    }

    private func appWait(_ peer: OpaquePointer, seconds: TimeInterval,
                         condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        repeat {
            linphone_core_iterate(peer)
            if condition() { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.03))
        } while Date() < deadline
        return condition()
    }

    func testApplicationRecordingLifecycle() throws {
        try prepareDirectory()
        let context = CoreContext.shared
        let startupDeadline = Date().addingTimeInterval(30)
        while !context.coreIsStarted && Date() < startupDeadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        guard context.coreIsStarted else {
            XCTFail("Hosted application core did not start")
            return
        }

        // Restrict test to a fresh simulator without non-loopback accounts.
        let safe = try onApplicationCore { core in
            core.calls.isEmpty && core.accountList.allSatisfy {
                $0.params?.identityAddress?.domain == "127.0.0.1"
            }
        }
        guard safe else {
            XCTFail("Application lifecycle test requires an isolated simulator core")
            return
        }
        let appTone = directory.appendingPathComponent("app-lifecycle-local-source.wav")
        let peerTone = directory.appendingPathComponent("app-lifecycle-remote-source.wav")
        try writeTone(400, to: appTone)
        try writeTone(900, to: peerTone)

        let original = try onApplicationCore { core in
            let raw = core.getCobject
            return (
                AppServices.corePreferences.automaticallyStartCallRecording,
                AppServices.corePreferences.disableCallRecordings,
                linphone_core_get_use_files(raw),
                linphone_core_get_play_file(raw).map { String(cString: $0) },
                linphone_core_get_record_file(raw).map { String(cString: $0) },
                linphone_core_record_aware_enabled(raw)
            )
        }
        defer {
            _ = try? onApplicationCore { core in
                let raw = core.getCobject
                linphone_core_terminate_all_calls(raw)
                AppServices.corePreferences.automaticallyStartCallRecording = original.0
                AppServices.corePreferences.disableCallRecordings = original.1
                linphone_core_set_use_files(raw, original.2)
                if let path = original.3 { linphone_core_set_play_file(raw, path) }
                else { linphone_core_set_play_file(raw, nil) }
                if let path = original.4 { linphone_core_set_record_file(raw, path) }
                else { linphone_core_set_record_file(raw, nil) }
                linphone_core_set_record_aware_enabled(raw, original.5)
            }
        }
        try onApplicationCore { core in
            let raw = core.getCobject
            linphone_core_set_use_files(raw, 1)
            linphone_core_set_play_file(raw, appTone.path)
            linphone_core_set_record_file(raw, self.directory.appendingPathComponent("app-lifecycle-received.wav").path)
            linphone_core_set_record_aware_enabled(raw, 1)
        }

        // One test-host view model, exercising the real published state and toggle.
        let viewModel = CallViewModel()
        for (incoming, automatic, disabled, untilHangup) in [
            (false, true, false, false), (true, true, false, true),
            (false, false, false, false), (false, true, true, false)
        ] {
            let tag = "\(incoming ? "incoming" : "outgoing")-\(automatic ? "auto" : "manual")-\(disabled ? "blocked" : "allowed")"
            let peer = try makeCore("app-peer-\(tag)")
            defer { dispose(peer) }
            linphone_core_set_use_files(peer, 1)
            linphone_core_set_play_file(peer, peerTone.path)
            linphone_core_set_record_file(peer, directory.appendingPathComponent("app-peer-\(tag)-received.wav").path)
            linphone_core_set_record_aware_enabled(peer, 1)

            try onApplicationCore { _ in
                AppServices.corePreferences.automaticallyStartCallRecording = automatic
                AppServices.corePreferences.disableCallRecordings = disabled
            }

            if incoming {
                let port = try onApplicationCore { core -> Int32 in
                    guard let transports = linphone_core_get_transports_used(core.getCobject) else { return 0 }
                    defer { linphone_transports_unref(transports) }
                    return linphone_transports_get_udp_port(transports)
                }
                guard port > 0 else { XCTFail("Application UDP transport unavailable"); return }
                let factory = try XCTUnwrap(linphone_factory_get())
                let addr = try XCTUnwrap(linphone_factory_create_address(factory, "sip:app@127.0.0.1:\(port);transport=udp"))
                defer { linphone_address_unref(addr) }
                let params = try XCTUnwrap(linphone_core_create_call_params(peer, nil))
                defer { linphone_call_params_unref(params) }
                linphone_call_params_enable_video(params, 0)
                guard linphone_core_invite_address_with_params(peer, addr, params) != nil else {
                    XCTFail("Peer could not place incoming call"); return
                }
                guard appWait(peer, seconds: 15, condition: {
                    (try? self.onApplicationCore { $0.calls.contains { $0.state == .IncomingReceived } }) == true
                }) else { XCTFail("Application did not receive call"); return }
                XCTAssertFalse(viewModel.isRecording, "No recording published before answering: \(tag)")
                let answered = try onApplicationCore { core -> Bool in
                    guard let call = core.calls.first(where: { $0.state == .IncomingReceived }),
                          !call.isRecording else { return false }
                    // Bind before the next media-state transition, then let the real
                    // Core/TelecomManager notifications drive the published state.
                    viewModel.currentCall = call
                    TelecomManager.shared.acceptCall(core: core, call: call, hasVideo: false)
                    return true
                }
                guard answered else { XCTFail("Could not bind the not-yet-recording incoming call: \(tag)"); return }
            } else {
                let transports = try XCTUnwrap(linphone_core_get_transports_used(peer))
                let port = linphone_transports_get_udp_port(transports)
                linphone_transports_unref(transports)
                guard port > 0 else { XCTFail("Peer UDP transport unavailable"); return }
                let started = try onApplicationCore { core -> Bool in
                    do {
                        let addr = try Factory.Instance.createAddress(addr: "sip:app-peer-\(tag)@127.0.0.1:\(port);transport=udp")
                        try TelecomManager.shared.doCall(core: core, addr: addr, isSas: false, isVideo: false)
                        return true
                    } catch { return false }
                }
                guard started else { XCTFail("Application doCall failed"); return }
                guard appWait(peer, seconds: 15, condition: {
                    linphone_core_get_current_call(peer) != nil
                }) else { XCTFail("Peer did not receive call"); return }
                let call = try XCTUnwrap(linphone_core_get_current_call(peer))
                let answer = try XCTUnwrap(linphone_core_create_call_params(peer, call))
                defer { linphone_call_params_unref(answer) }
                linphone_call_params_enable_video(answer, 0)
                XCTAssertEqual(linphone_call_accept_with_params(call, answer), 0)
            }

            guard appWait(peer, seconds: 20, condition: {
                (try? self.onApplicationCore { $0.currentCall?.state == .StreamsRunning }) == true
            }) else { XCTFail("Application did not reach StreamsRunning: \(tag)"); return }

            let destination = try onApplicationCore { core -> String? in
                // The incoming path is already bound; do not reattach after media starts.
                if !incoming { viewModel.currentCall = core.currentCall }
                return core.currentCall?.params?.recordFile
            }
            let file = URL(fileURLWithPath: try XCTUnwrap(destination))
            if !incoming { viewModel.refreshLocalRecordingState() }
            let expected = automatic && !disabled
            XCTAssertTrue(appWait(peer, seconds: 5) {
                (try? self.onApplicationCore { $0.currentCall?.isRecording == expected }) == true
                    && viewModel.isRecording == expected
            }, incoming ? "Incoming recorder state must publish through app notifications without refresh: \(tag)"
                        : "Initial recorder and published state: \(tag)")

            if disabled {
                viewModel.toggleRecording()
                _ = appWait(peer, seconds: 1) { false }
                XCTAssertFalse(viewModel.isRecording, "Policy must block manual start")
                XCTAssertFalse(FileManager.default.fileExists(atPath: file.path), "Policy must block recording output")
            } else if !automatic {
                // Enabling automatic recording during this call must not arm a future
                // StreamsRunning event. Manual recording remains available.
                try onApplicationCore { _ in AppServices.corePreferences.automaticallyStartCallRecording = true }
                let paused = try onApplicationCore { core -> Bool in
                    guard let call = core.currentCall else { return false }
                    return linphone_call_pause(call.getCobject) == 0
                }
                XCTAssertTrue(paused)
                XCTAssertTrue(appWait(peer, seconds: 10) {
                    (try? self.onApplicationCore { core in core.calls.first?.state == .Paused }) == true
                })
                let resumed = try onApplicationCore { core -> Bool in
                    guard let call = core.calls.first else { return false }
                    return linphone_call_resume(call.getCobject) == 0
                }
                XCTAssertTrue(resumed)
                XCTAssertTrue(appWait(peer, seconds: 15) {
                    (try? self.onApplicationCore { $0.currentCall?.state == .StreamsRunning }) == true
                })
                XCTAssertFalse(try onApplicationCore { $0.currentCall?.isRecording ?? true })
                viewModel.toggleRecording()
                XCTAssertTrue(appWait(peer, seconds: 5) { viewModel.isRecording })
            }

            if untilHangup {
                _ = appWait(peer, seconds: 5) { false }
                XCTAssertTrue(viewModel.isRecording)
            } else if !disabled {
                _ = appWait(peer, seconds: 5) { false }
                viewModel.toggleRecording()
                XCTAssertTrue(appWait(peer, seconds: 5) {
                    !viewModel.isRecording &&
                        (try? self.onApplicationCore { $0.currentCall?.isRecording == false }) == true
                }, "Manual stop must update UI and SDK: \(tag)")
                let before = try Data(contentsOf: file)
                XCTAssertGreaterThan(before.count, 1000)
                // The record-aware SIP update can outlive the local recorder/UI change.
                // Keep driving the peer while waiting, and check + pause on the same core turn.
                var pauseCode: Int32?
                let requestedPause = appWait(peer, seconds: 15) {
                    pauseCode = try? self.onApplicationCore { core -> Int32? in
                        guard let call = core.currentCall, call.state == .StreamsRunning else { return nil }
                        return linphone_call_pause(call.getCobject)
                    }
                    return pauseCode != nil
                }
                guard requestedPause, pauseCode == 0 else {
                    XCTFail("Could not request hold from StreamsRunning after recording stopped: \(tag), code \(String(describing: pauseCode))")
                    return
                }
                guard appWait(peer, seconds: 10, condition: {
                    (try? self.onApplicationCore { $0.calls.first?.state == .Paused }) == true
                }) else {
                    XCTFail("Call did not enter Paused after hold: \(tag)")
                    return
                }
                let resumed = try onApplicationCore { core -> Bool in
                    guard let call = core.calls.first, call.state == .Paused else { return false }
                    return linphone_call_resume(call.getCobject) == 0
                }
                guard resumed, appWait(peer, seconds: 15, condition: {
                    (try? self.onApplicationCore { $0.currentCall?.state == .StreamsRunning }) == true
                }) else {
                    XCTFail("Call did not return to StreamsRunning after resume: \(tag)")
                    return
                }
                XCTAssertFalse(try onApplicationCore { $0.currentCall?.isRecording ?? true })
                XCTAssertFalse(viewModel.isRecording)
                XCTAssertEqual(try Data(contentsOf: file), before, "Hold/resume after stop must not overwrite recorded audio")
                try before.write(to: directory.appendingPathComponent("app-lifecycle-\(tag).mkv"), options: .atomic)
            }

            try onApplicationCore { core in linphone_core_terminate_all_calls(core.getCobject) }
            XCTAssertTrue(appWait(peer, seconds: 10) {
                (try? self.onApplicationCore { $0.calls.isEmpty }) == true &&
                    linphone_core_get_calls_nb(peer) == 0
            }, "Calls must terminate: \(tag)")
            XCTAssertTrue(appWait(peer, seconds: 5) { !viewModel.isRecording })
            if untilHangup {
                let recording = try Data(contentsOf: file)
                XCTAssertGreaterThan(recording.count, 1000)
                try recording.write(to: directory.appendingPathComponent("app-lifecycle-\(tag).mkv"), options: .atomic)
            }
            try onApplicationCore { _ in viewModel.currentCall = nil }
        }
    }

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

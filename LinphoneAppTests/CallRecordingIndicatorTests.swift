import XCTest
import Foundation
import linphone
import linphonesw
@testable import LinphoneApp

// Loopback SIP test using the hosted application's real recorder and call view model.
final class CallRecordingIndicatorTests: XCTestCase {
    private var directory: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("recording-qualification", isDirectory: true)
    }

    private func prepareDirectory() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    private func makeCore(_ name: String) throws -> OpaquePointer {
        let factory = try XCTUnwrap(linphone_factory_get())
        let core = try XCTUnwrap(linphone_factory_create_core_3(
            factory, directory.appendingPathComponent("\(name).rc").path, nil, nil))
        let config = linphone_core_get_config(core)
        linphone_config_set_int(config, "sip", "guess_hostname", 0)
        linphone_config_set_string(config, "storage", "uri", "null")
        linphone_core_set_auto_iterate_enabled(core, 0)
        linphone_core_set_push_notification_enabled(core, 0)
        linphone_core_enable_ipv6(core, 0)
        linphone_core_enable_video_capture(core, 0)
        linphone_core_enable_video_display(core, 0)
        linphone_core_set_audio_port(core, -1)
        linphone_core_enable_record_aware(core, 0)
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

    func testManualIndicatorAndRecorderNotifications() throws {
        try prepareDirectory()
        let context = CoreContext.shared
        let deadline = Date().addingTimeInterval(30)
        while !context.coreIsStarted && Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        guard context.coreIsStarted else { XCTFail("Hosted application core unavailable"); return }
        let safe = try onApplicationCore { core in
            core.calls.isEmpty && core.accountList.allSatisfy {
                $0.params?.identityAddress?.domain == "127.0.0.1"
            }
        }
        XCTAssertTrue(safe)
        guard safe else { return }
        let peer = try makeCore("indicator-peer")
        defer { dispose(peer) }
        let local = directory.appendingPathComponent("indicator-local.wav")
        let remote = directory.appendingPathComponent("indicator-peer.wav")
        try writeTone(400, to: local)
        try writeTone(900, to: remote)
        linphone_core_set_use_files(peer, 1)
        linphone_core_set_play_file(peer, remote.path)
        linphone_core_set_record_file(peer, directory.appendingPathComponent("indicator-peer-rx.wav").path)

        // The shipping app deliberately defaults to unbound UDP (-2).
        // Enable only an ephemeral UDP listener in this isolated XCTest host.
        let originalTransports = try XCTUnwrap(try onApplicationCore {
            linphone_core_get_transports($0.getCobject)
        })
        let savedSettings = try onApplicationCore { core in
            let raw = core.getCobject
            return (
                automatic: AppServices.corePreferences.automaticallyStartCallRecording,
                disabled: AppServices.corePreferences.disableCallRecordings,
                recordAware: linphone_core_record_aware_enabled(raw),
                useFiles: linphone_core_get_use_files(raw),
                playFile: linphone_core_get_play_file(raw).map { String(cString: $0) },
                recordFile: linphone_core_get_record_file(raw).map { String(cString: $0) }
            )
        }
        defer {
            _ = try? onApplicationCore { core in
                linphone_core_terminate_all_calls(core.getCobject)
                let raw = core.getCobject
                _ = linphone_core_set_transports(raw, originalTransports)
                AppServices.corePreferences.automaticallyStartCallRecording = savedSettings.automatic
                AppServices.corePreferences.disableCallRecordings = savedSettings.disabled
                linphone_core_enable_record_aware(raw, savedSettings.recordAware)
                linphone_core_set_use_files(raw, savedSettings.useFiles)
                if let file = savedSettings.playFile {
                    file.withCString { linphone_core_set_play_file(raw, $0) }
                } else {
                    linphone_core_set_play_file(raw, nil)
                }
                if let file = savedSettings.recordFile {
                    file.withCString { linphone_core_set_record_file(raw, $0) }
                } else {
                    linphone_core_set_record_file(raw, nil)
                }
            }
            linphone_transports_unref(originalTransports)
        }
        let configured = try onApplicationCore { core -> Bool in
            let raw = core.getCobject
            AppServices.corePreferences.automaticallyStartCallRecording = false
            AppServices.corePreferences.disableCallRecordings = false
            linphone_core_enable_record_aware(raw, 0)
            linphone_core_set_use_files(raw, 1)
            linphone_core_set_play_file(raw, local.path)
            linphone_core_set_record_file(raw, self.directory.appendingPathComponent("indicator-local-rx.wav").path)
            guard let transports = linphone_core_get_transports(raw) else { return false }
            defer { linphone_transports_unref(transports) }
            linphone_transports_set_udp_port(transports, -1)
            return linphone_core_set_transports(raw, transports) == 0
        }
        guard configured else { XCTFail("Could not configure ephemeral UDP in the test host"); return }
        var port: Int32 = -2
        let bound = appWait(peer, seconds: 5) {
            port = (try? self.onApplicationCore { core -> Int32 in
                guard let used = linphone_core_get_transports_used(core.getCobject) else { return -2 }
                defer { linphone_transports_unref(used) }
                return linphone_transports_get_udp_port(used)
            }) ?? -2
            return port > 0
        }
        guard bound else { XCTFail("Application test UDP listener did not bind: \(port)"); return }
        let factory = try XCTUnwrap(linphone_factory_get())
        let addr = try XCTUnwrap(linphone_factory_create_address(factory, "sip:app@127.0.0.1:\(port);transport=udp"))
        defer { linphone_address_unref(addr) }
        let params = try XCTUnwrap(linphone_core_create_call_params(peer, nil))
        defer { linphone_call_params_unref(params) }
        linphone_call_params_enable_video(params, 0)
        _ = try XCTUnwrap(linphone_core_invite_address_with_params(peer, addr, params))
        guard appWait(peer, seconds: 15, condition: {
            (try? self.onApplicationCore { $0.calls.contains { $0.state == .IncomingReceived } }) == true
        }) else { XCTFail("Application did not receive call"); return }

        let vm = CallViewModel()
        let answered = try onApplicationCore { core -> Bool in
            guard let call = core.calls.first(where: { $0.state == .IncomingReceived }),
                  !call.isLocalRecordingActive else { return false }
            vm.currentCall = call
            TelecomManager.shared.acceptCall(core: core, call: call, hasVideo: false)
            return true
        }
        guard answered else { XCTFail("Could not bind call before answering"); return }
        guard appWait(peer, seconds: 20, condition: {
            (try? self.onApplicationCore { $0.currentCall?.state == .StreamsRunning }) == true
        }) else { XCTFail("Application did not reach StreamsRunning"); return }

        func expectState(_ expected: Bool, _ why: String) {
            XCTAssertTrue(appWait(peer, seconds: 8) {
                (try? self.onApplicationCore { $0.currentCall?.isLocalRecordingActive == expected }) == true &&
                    vm.isRecording == expected
            }, why)
        }
        expectState(false, "Manual-only call must begin with recorder and indicator OFF")
        vm.toggleRecording()
        expectState(true, "Record button must start the actual recorder and publish ON")

        _ = appWait(peer, seconds: 4) { false }
        let rawPath = try onApplicationCore { $0.currentCall?.params?.recordFile }
        let file = URL(fileURLWithPath: try XCTUnwrap(rawPath))
        vm.toggleRecording()
        expectState(false, "Record button must stop the actual recorder and publish OFF")
        let recorded = try Data(contentsOf: file)
        XCTAssertGreaterThan(recorded.count, 1000)
        try recorded.write(to: directory.appendingPathComponent("indicator-manual.mkv"))

        // Change recorder state outside the view model and drive a real call-state transition.
        // No reattachment, direct refresh, or artificial notification is allowed.
        let started = try onApplicationCore { core -> Bool in
            guard let call = core.currentCall, call.state == .StreamsRunning else { return false }
            call.startRecording()
            return call.isLocalRecordingActive
        }
        XCTAssertTrue(started, "Recorder must have started outside the view model")
        var pauseCode: Int32?
        let requestedPause = appWait(peer, seconds: 10) {
            pauseCode = try? self.onApplicationCore { core -> Int32? in
                guard let call = core.currentCall, call.state == .StreamsRunning else { return nil }
                return linphone_call_pause(call.getCobject)
            }
            return pauseCode != nil
        }
        guard requestedPause && pauseCode == 0 else { XCTFail("Could not request hold"); return }
        guard appWait(peer, seconds: 10, condition: {
            (try? self.onApplicationCore { $0.calls.first?.state == .Paused }) == true
        }) else { XCTFail("Call did not enter Paused"); return }
        let resumed = try onApplicationCore { core -> Bool in
            guard let call = core.calls.first, call.state == .Paused else { return false }
            return linphone_call_resume(call.getCobject) == 0
        }
        guard resumed, appWait(peer, seconds: 15, condition: {
            (try? self.onApplicationCore { $0.currentCall?.state == .StreamsRunning }) == true
        }) else { XCTFail("Call did not return to StreamsRunning"); return }
        expectState(true, "Real call notifications must publish ON without forced refresh or reattachment")
        try onApplicationCore { core in linphone_core_terminate_all_calls(core.getCobject) }
        XCTAssertTrue(appWait(peer, seconds: 10) {
            (try? self.onApplicationCore { $0.calls.isEmpty }) == true && !vm.isRecording
        }, "Call termination must clear the indicator")
    }
}

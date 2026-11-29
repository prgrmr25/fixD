import CoreBluetooth
import DiagnosticsCore
import Foundation

/// One already connected adapter. The inspector retains ownership of the peripheral delegate.
@MainActor
final class FIXDLiveSession {
    enum Failure: LocalizedError {
        case disconnected
        case unsupportedCharacteristics
        case alreadyStarted
        case notReady
        case queueFull
        case subscription(String)
        case writeCapacity
        case write(String)
        case timeout(String)
        case invalidResponse(String)
        case rejectedSetup(String)
        case moduleAddressRequired
        case standardCANRestoreUnverified
        case cancelled

        var errorDescription: String? {
            switch self {
            case .disconnected: "The adapter is disconnected."
            case .unsupportedCharacteristics: "The selected GATT characteristics do not support this session."
            case .alreadyStarted: "An adapter session has already started on this connection."
            case .notReady: "Finish adapter setup before reading diagnostics."
            case .queueFull: "The adapter is already waiting on too many reads."
            case .subscription(let reason): "Couldn’t subscribe to adapter replies. \(reason)"
            case .writeCapacity: "The adapter cannot accept a complete command packet."
            case .write(let reason): "The Bluetooth write failed. \(reason)"
            case .timeout(let command): "The adapter timed out while handling \(command). Reconnect to try again."
            case .invalidResponse(let reason): "Invalid adapter reply. \(reason)"
            case .rejectedSetup(let command): "The adapter did not accept \(command)."
            case .moduleAddressRequired: "The Honda read needs a specific module address."
            case .standardCANRestoreUnverified: "Standard CAN did not respond after restoring the adapter settings. Reconnect to check again."
            case .cancelled: "The adapter session was cancelled."
            }
        }
    }

    private enum Phase {
        case idle
        case configuring
        case ready
        case invalidated(Failure)
    }

    private enum AdapterCommand: String {
        case reset = "ATZ"
        case defaults = "ATD"
        case echoOff = "ATE0"
        case linefeedsOff = "ATL0"
        case spacesOff = "ATS0"
        case headersOn = "ATH1"
        case autoProtocol = "ATSP0"
        case protocolNumber = "ATDPN"

        static let standardConfiguration: [Self] = [
            .defaults, .echoOff, .linefeedsOff, .spacesOff, .headersOn, .autoProtocol,
        ]

        var bytes: [UInt8] { Array((rawValue + "\r").utf8) }

        func accepted(_ reply: String) -> Bool {
            let rows = reply.split(whereSeparator: \.isNewline).map { line in
                line.trimmingCharacters(in: .whitespaces).uppercased()
            }.filter { row in
                !row.isEmpty && row.filter { !$0.isWhitespace } != rawValue
            }
            if self == .reset {
                return !rows.isEmpty && rows.allSatisfy {
                    !$0.contains("?") && !$0.contains("ERROR") && $0 != "STOPPED"
                }
            }
            return rows == ["OK"]
        }
    }

    private struct Exchange {
        let id: UUID
        let bytes: Data
        let command: String
        let timeout: Duration
        let continuation: CheckedContinuation<String, Error>
        var written = false
        var acknowledged = false
        var reply: String?
    }

    private let peripheral: CBPeripheral
    private let receive: CBCharacteristic
    private let transmit: CBCharacteristic
    private let writeType: CBCharacteristicWriteType

    private var phase = Phase.idle
    private var subscribed = false
    private var subscription: CheckedContinuation<Void, Error>?
    private var queue: [Exchange] = []
    private var active: Exchange?
    private var deadline: Task<Void, Never>?
    private var framer = ASCIIPromptFramer()
    private var pcmReplyCapture: AdapterReplyCapture?

    private var terminalFailure: Failure? {
        if case .invalidated(let failure) = phase {
            return failure
        }
        return nil
    }

    var isInvalidated: Bool { terminalFailure != nil }
    var isReady: Bool {
        if case .ready = phase { return true }
        return false
    }

    init(peripheral: CBPeripheral, receive: CBCharacteristic, transmit: CBCharacteristic) throws {
        guard peripheral.state == .connected else { throw Failure.disconnected }
        guard receive !== transmit,
              let service = receive.service,
              transmit.service === service,
              service.peripheral === peripheral,
              !receive.properties.intersection([.notify, .indicate]).isEmpty else {
            throw Failure.unsupportedCharacteristics
        }

        if transmit.properties.contains(.write) {
            writeType = .withResponse
        } else if transmit.properties.contains(.writeWithoutResponse) {
            writeType = .withoutResponse
        } else {
            throw Failure.unsupportedCharacteristics
        }

        self.peripheral = peripheral
        self.receive = receive
        self.transmit = transmit
    }

    /// Sets the adapter’s local defaults, then selects automatic protocol detection.
    /// The caller can request supported PIDs first and query ATDPN once that reply arrives.
    func start() async throws {
        guard case .idle = phase else { throw terminalFailure ?? Failure.alreadyStarted }
        phase = .configuring

        do {
            try await subscribe()
            try await configureAdapter([.reset] + AdapterCommand.standardConfiguration)
            try Task.checkCancellation()
            guard case .configuring = phase else { throw terminalFailure ?? Failure.notReady }
            phase = .ready
        } catch {
            invalidate(because: error as? Failure ?? .cancelled)
            throw error
        }
    }

    /// Returns the raw prompt-delimited reply for a fixed read-only request.
    func read(_ request: DiagnosticRequest) async throws -> String {
        guard case .ready = phase else { throw terminalFailure ?? Failure.notReady }
        switch request {
        case .hondaData, .hondaTransmissionData, .hondaModuleRead: throw Failure.moduleAddressRequired
        case .currentData, .troubleCodes, .monitorData: break
        }
        let timeout: Duration
        if case .currentData(.supported01Through20) = request {
            timeout = .seconds(20)
        } else {
            timeout = .seconds(10)
        }
        return try await exchange(ASCIIPromptFramer.encode(request), timeout: timeout)
    }

    enum PCMCaptureCondition: String, CaseIterable, Identifiable {
        case ignitionOnEngineOff = "Ignition on, engine off"
        case idling = "Engine idling"

        var id: Self { self }
    }

    enum OilWarningLamp: String, CaseIterable, Identifiable {
        case on = "On"
        case off = "Off"
        case notRecorded = "Not recorded"

        var id: Self { self }
    }

    enum ModuleCheck: Equatable {
        case standard
        case comparePCMOutput
        case additionalReads
        case knockEvidence
        case pcmCapture(condition: PCMCaptureCondition, oilWarningLamp: OilWarningLamp)

        func capturesPCMReadings(for probe: HondaModuleProbe) -> Bool {
            switch self {
            case .standard, .pcmCapture: return probe == .powertrain
            case .comparePCMOutput, .additionalReads, .knockEvidence: return false
            }
        }
    }

    struct ModuleReadTally {
        let confirmed: Int
        let attempted: Int
    }

    struct ModuleExchange {
        let directedControl: String?
        let hondaReply: String
        let transmissionDataReply: String?
        let additionalReads: ModuleReadTally?
        let pcmReadings: HondaPCMReadingsSnapshot?
    }

    /// Temporarily forces standard ISO 14230-4 (fast init), then restores the usual adapter settings.
    /// The stock FIXD command transport cannot send the independent DIAG-H candidate as raw bytes.
    func checkSHAWDKLine(trace: (String) -> Void) async throws -> String {
        guard case .ready = phase else { throw terminalFailure ?? Failure.notReady }
        phase = .configuring
        do {
            let message = try await tryStandardKLineRead(trace: trace)
            trace("Standard K-line probe result: " + message)
            let restoredResponders = try await restoreStandardConnection(trace: trace)
            guard !restoredResponders.isEmpty else { throw Failure.standardCANRestoreUnverified }
            try Task.checkCancellation()
            guard case .configuring = phase else { throw terminalFailure ?? Failure.notReady }
            phase = .ready
            return message
        } catch {
            invalidate(because: error as? Failure ?? .cancelled)
            throw error
        }
    }

    private func tryStandardKLineRead(trace: (String) -> Void) async throws -> String {
        let identity = try await exchange(Array("ATI\r".utf8), timeout: .seconds(5))
        trace(Self.traceLine("Adapter identity (ATI)", reply: identity))
        let closed = try await selectModuleSetting("ATPC", optional: true, trace: trace)
        if !closed {
            trace("FIXD declined the protocol close command. Resetting its local settings before K-line selection.")
            try await configureAdapter([.reset] + AdapterCommand.standardConfiguration)
        }
        guard try await selectModuleSetting("ATSP5", optional: true, trace: trace) else {
            return "FIXD did not accept standard K-line protocol selection."
        }

        let protocolBeforeRead = try await exchange(AdapterCommand.protocolNumber.bytes, timeout: .seconds(5))
        trace(Self.traceLine("Protocol before standard read (ATDPN)", reply: protocolBeforeRead))
        let request = DiagnosticRequest.currentData(.supported01Through20)
        let started = DispatchTime.now().uptimeNanoseconds
        let reply = try await exchange(ASCIIPromptFramer.encode(request), timeout: .seconds(10))
        let milliseconds = (DispatchTime.now().uptimeNanoseconds - started) / 1_000_000
        trace(Self.traceLine("Standard read 0100 after selecting K-line", reply: reply))
        trace("Standard read completed in \(milliseconds) ms through the adapter prompt.")
        let protocolAfterRead = try await exchange(AdapterCommand.protocolNumber.bytes, timeout: .seconds(5))
        trace(Self.traceLine("Protocol after standard read (ATDPN)", reply: protocolAfterRead))

        switch HondaSHAWDKLine.assessStandardProbe(reply: reply, protocolAfterRead: protocolAfterRead) {
        case .validResponse:
            return "A standard K-line ECU replied. SH-AWD communication remains unverified."
        case .noData:
            return "The standard K-line request returned no data. SH-AWD communication remains unverified."
        case .initializationFailed:
            return "FIXD reported that standard K-line initialization failed."
        case .unrecognized:
            return "The adapter reply could not be verified as a standard K-line response."
        case .canResponse(let responders):
            trace("CAN responders during the standard probe: " + responders.joined(separator: ", "))
            return "The standard request returned CAN frames. The pin-7 result is inconclusive."
        case .protocolUnconfirmed:
            return "FIXD did not confirm forced K-line mode after the standard read."
        }
    }

    /// Selects one allowlisted module and restores standard configuration before handing the link back.
    func readModule(
        _ probe: HondaModuleProbe,
        checkDirectedOBD: Bool,
        check: ModuleCheck,
        trace: (String) -> Void
    ) async throws -> ModuleExchange {
        guard case .ready = phase else { throw terminalFailure ?? Failure.notReady }
        phase = .configuring

        do {
            // Some ELM-compatible adapters reject optional commands. The defaults
            // still supply priority 0x18, and the parser always checks the responder.
            try await selectModuleSetting("ATCP18", optional: true, trace: trace)
            let header = "ATSH" + String(probe.requestCANID.suffix(6))
            try await selectModuleSetting(header, optional: false, trace: trace)

            let control = DiagnosticRequest.currentData(.supported01Through20)
            var directedControl: String?
            if checkDirectedOBD {
                directedControl = try await exchange(ASCIIPromptFramer.encode(control), timeout: .seconds(10))
                if let directedControl {
                    trace(Self.traceLine("Directed standard 0100", reply: directedControl))
                }
            }

            // Observe the standard control before narrowing the receive filter.
            let filterAccepted = try await selectModuleSetting("ATCRA" + probe.responseCANID, optional: true, trace: trace)
            try await configureModuleReceiveWindow(trace: trace)

            let collectsKnockEvidence = check == .knockEvidence && probe == .powertrain
            var additionalReads: ModuleReadTally?
            if check == .additionalReads, probe == .powertrain {
                trace("Comparing a short PCM record with a same-length control and the original data list.")
                additionalReads = try await testAdditionalReads(
                    [.pcmIdentification, .pcmSameLengthControl],
                    trace: trace
                )
            }

            let capturesPCMReadings = check.capturesPCMReadings(for: probe)
            var matchesOilWarningPCM = false
            if capturesPCMReadings || collectsKnockEvidence {
                let identification = try await readModuleRecord(
                    .hondaModuleRead(.pcmIdentification), label: "PCM identification", trace: trace
                )
                matchesOilWarningPCM = ELMResponseParser.matchesMDXOilWarningPCM(identificationReply: identification)
                trace(matchesOilWarningPCM
                      ? "The PCM identification matches the tested MDX profile."
                      : "The PCM identification did not confirm the tested MDX profile.")
            }

            let request: DiagnosticRequest = collectsKnockEvidence ? .hondaModuleRead(.pcmKnock) : .hondaData(probe)
            var reply = try await readModuleRecord(request, label: "Honda read", trace: trace)
            if collectsKnockEvidence {
                if let note = HondaModuleDataReport.note(for: .pcmKnock, reply: reply) { trace(note) }
                additionalReads = try await testAdditionalReads(
                    [.pcmKnockCircuit, .pcmCylinderKnockRetard],
                    trace: trace,
                    includeFieldNotes: true
                )
                // The tested truncation leaves 52 body bytes and drops only the final CAN frame.
                if ELMResponseParser.hondaReadBodyPrefix(reply: reply, for: .pcmKnock)?.count == 52 {
                    if matchesOilWarningPCM, filterAccepted {
                        if let completeReply = try await recoverKnockReply(trace: trace) {
                            reply = completeReply
                            if let note = HondaModuleDataReport.note(for: .pcmKnock, reply: reply) { trace(note) }
                        }
                    } else {
                        trace("The PCM reply retry requires the tested PCM identity and an acknowledged exact receive filter.")
                    }
                }
            }
            var pcmReadings: HondaPCMReadingsSnapshot?
            if capturesPCMReadings {
                let observedLamp: OilWarningLamp?
                if case .pcmCapture(_, let lamp) = check {
                    observedLamp = lamp
                } else {
                    observedLamp = nil
                }
                pcmReadings = try await capturePCMReadings(
                    oilReply: reply,
                    matchesOilWarningPCM: matchesOilWarningPCM,
                    observedLamp: observedLamp,
                    trace: trace
                )
            }
            if check == .comparePCMOutput, probe == .powertrain, Self.endedEarly(reply, for: request) {
                // Change only ASCII output spacing to test whether reply size affects truncation.
                // The directed address, receive timing, and flow control stay the same.
                if try await selectModuleSetting("ATS1", optional: true, trace: trace) {
                    let candidate = try await readModuleRecord(request, label: "Spaced Honda retry", trace: trace)
                    if let first = try? ELMResponseParser.parse(candidate, for: request).first,
                       case .manufacturerData = first.outcome {
                        reply = candidate
                    } else {
                        trace("The retry did not return a complete record. The original incomplete reply was retained.")
                    }
                } else {
                    trace("The adapter declined spaced output. The original incomplete reply was retained.")
                }
            }
            var transmissionDataReply: String?
            if probe == .transmission {
                if HondaAutomaticTransmission.identification(reply: reply) != nil {
                    transmissionDataReply = try await readModuleRecord(
                        .hondaTransmissionData,
                        label: "Transmission data list",
                        trace: trace
                    )
                    if check == .additionalReads {
                        if let transmissionDataReply, let note = HondaModuleDataReport.transmissionDataNote(reply: transmissionDataReply) {
                            trace(note)
                        }
                        additionalReads = try await testAdditionalReads(
                            [.transmissionSolenoids, .transmissionSwitches, .transmissionLockupData],
                            trace: trace,
                            includeFieldNotes: true
                        )
                    }
                } else if check == .additionalReads {
                    trace("The transmission identification read did not validate. Candidate data tests were skipped.")
                }
            }

            let responders = try await restoreStandardConnection(trace: trace)
            if responders.isEmpty, capturesPCMReadings || check == .additionalReads || collectsKnockEvidence {
                throw Failure.standardCANRestoreUnverified
            }

            try Task.checkCancellation()
            guard case .configuring = phase else { throw terminalFailure ?? Failure.notReady }
            phase = .ready
            return ModuleExchange(
                directedControl: directedControl,
                hondaReply: reply,
                transmissionDataReply: transmissionDataReply,
                additionalReads: additionalReads,
                pcmReadings: pcmReadings
            )
        } catch {
            // A timed-out request or failed restore must not leave a usable targeted header.
            invalidate(because: error as? Failure ?? .cancelled)
            throw error
        }
    }

    @discardableResult
    private func restoreStandardConnection(trace: (String) -> Void) async throws -> [String] {
        try await configureAdapter(AdapterCommand.standardConfiguration)
        trace("Adapter acknowledged standard configuration restore, including default receive timing.")

        let control = DiagnosticRequest.currentData(.supported01Through20)
        let restored = try await exchange(ASCIIPromptFramer.encode(control), timeout: .seconds(10))
        trace(Self.traceLine("Functional standard 0100 after restore", reply: restored))
        let responders = HondaModuleProbe.functionalControlResponders(reply: restored)
        if responders.isEmpty {
            trace("No valid standard 29-bit responders confirmed after restore.")
        } else {
            trace("Standard responders after restore: " + responders.joined(separator: ", "))
        }
        return responders
    }

    private func capturePCMReadings(
        oilReply: String,
        matchesOilWarningPCM: Bool,
        observedLamp: OilWarningLamp?,
        trace: (String) -> Void
    ) async throws -> HondaPCMReadingsSnapshot? {
        var oilWarningActive: Bool?
        if let bit = ELMResponseParser.pcmOilPressureSwitchCandidateBit(reply: oilReply) {
            trace("Oil warning switch, raw 2661 bit: \(bit).")
            // The dash light was on for raw 1 and off for raw 0 in the MDX profile captures.
            let state = bit == 1
            if !matchesOilWarningPCM {
                trace("The oil pressure warning state is unavailable for this PCM identification.")
            } else if let observedLamp, observedLamp != .notRecorded, (observedLamp == .on) != state {
                trace("The recorded dash light disagreed with the PCM warning indication. The On/Off result is unavailable.")
            } else {
                oilWarningActive = state
                trace("Oil pressure warning (2011 MDX profile): " + (state ? "On" : "Off"))
            }
        } else {
            trace("The 2661 reply did not provide a usable oil warning switch bit.")
        }

        var knock: HondaPCMKnockReadings?
        let reads: [HondaModuleRead] = observedLamp == nil ? [.pcmKnock] : [.pcmRockerArmSwitches, .pcmKnock]
        let confirmed = try await testAdditionalReads(reads, trace: trace) { read, reply in
            if read == .pcmKnock {
                knock = ELMResponseParser.pcmKnockReferenceReadings(reply: reply)
            }
        }
        if let knock {
            trace(String(format: "Knock reference: %.2f° advance, %.2f° retard, control factor %.3f (%d of 57 payload bytes).",
                         knock.advanceDegrees, knock.retardDegrees, knock.controlFactor, knock.receivedPayloadBytes))
        } else {
            trace("The 2662 reply did not provide usable knock reference fields.")
        }

        trace("\(confirmed.confirmed) of \(confirmed.attempted) additional PCM reads returned complete records.")
        guard oilWarningActive != nil || knock != nil else { return nil }
        return HondaPCMReadingsSnapshot(
            capturedAt: .now,
            ecu: HondaModuleProbe.powertrain.responseCANID,
            oilWarningActive: oilWarningActive,
            knock: knock
        )
    }

    private func testAdditionalReads(
        _ reads: [HondaModuleRead],
        trace: (String) -> Void,
        includeFieldNotes: Bool = false,
        onReply: (HondaModuleRead, String) -> Void = { _, _ in }
    ) async throws -> ModuleReadTally {
        var confirmed = 0
        for read in reads {
            let request = DiagnosticRequest.hondaModuleRead(read)
            let reply = try await readModuleRecord(request, label: "Honda read test", trace: trace)
            onReply(read, reply)
            if includeFieldNotes, let note = HondaModuleDataReport.note(for: read, reply: reply) {
                trace(note)
            }
            if let response = try? ELMResponseParser.parse(reply, for: request).first,
               case .manufacturerData = response.outcome {
                confirmed += 1
            }
        }
        return ModuleReadTally(confirmed: confirmed, attempted: reads.count)
    }

    private func recoverKnockReply(trace: (String) -> Void) async throws -> String? {
        let counted = PCMReplyRecoveryRead.countedKnock
        trace("Retrying the same PCM read with FIXD's nine-frame response count.")
        let countedReply = try await readModuleRecord(
            counted.request, label: "Nine-frame Honda retry", trace: trace, recoveryRead: counted
        )
        if Self.completeKnockReply(countedReply) {
            trace("The nine-frame retry returned a complete 2662 record, including frame 28.")
            return countedReply
        }

        trace("The nine-frame retry did not return a complete 2662 record.")
        guard try await selectModuleSetting("ATCFC1", optional: true, trace: trace),
              try await selectModuleSetting("ATCAF0", optional: true, trace: trace) else {
            trace("The adapter declined the raw CAN comparison settings.")
            return nil
        }

        let identity = PCMReplyRecoveryRead.rawIdentification
        let identityReply = try await readModuleRecord(
            identity.request, label: "Raw CAN PCM identification", trace: trace, recoveryRead: identity
        )
        guard ELMResponseParser.matchesMDXOilWarningPCM(identificationReply: identityReply) else {
            trace("Raw CAN did not reproduce the expected PCM identification. The raw 2662 retry was skipped.")
            return nil
        }

        let raw = PCMReplyRecoveryRead.rawKnock
        let rawReply = try await readModuleRecord(
            raw.request, label: "Raw CAN Honda retry", trace: trace, recoveryRead: raw
        )
        guard Self.completeKnockReply(rawReply) else {
            trace("The raw CAN retry did not return a complete record. The initial incomplete reply was retained.")
            return nil
        }
        trace("The raw CAN retry returned a complete 2662 record, including frame 28.")
        return rawReply
    }

    private static func completeKnockReply(_ reply: String) -> Bool {
        guard let response = try? ELMResponseParser.parse(reply, for: .hondaModuleRead(.pcmKnock)).first,
              case .manufacturerData = response.outcome else { return false }
        return true
    }

    private func readModuleRecord(
        _ request: DiagnosticRequest, label: String, trace: (String) -> Void,
        recoveryRead: PCMReplyRecoveryRead? = nil
    ) async throws -> String {
        let bytes = recoveryRead?.bytes ?? ASCIIPromptFramer.encode(request)
        let command = String(decoding: bytes.dropLast(), as: UTF8.self)
        switch request {
        case .hondaData(.powertrain):
            pcmReplyCapture = AdapterReplyCapture()
        case .hondaModuleRead(let read) where read.probe == .powertrain:
            pcmReplyCapture = AdapterReplyCapture()
        default:
            break
        }
        defer {
            if let capture = pcmReplyCapture {
                pcmReplyCapture = nil
                trace(Self.describePCMCapture(capture, label: label))
            }
        }
        let started = DispatchTime.now().uptimeNanoseconds
        let rawReply = try await exchange(bytes, timeout: .seconds(10))
        let milliseconds = (DispatchTime.now().uptimeNanoseconds - started) / 1_000_000
        trace(Self.traceLine(label + " " + command, reply: rawReply))
        trace("\(label) \(command) completed in \(milliseconds) ms through the adapter prompt.")
        let reply = recoveryRead?.replyForParsing(rawReply) ?? rawReply
        do {
            let responses = try ELMResponseParser.parse(reply, for: request) { responder, received, declared in
                trace("ECU \(responder.hexIdentifier) delivered \(received) of \(declared) announced ISO-TP payload bytes.")
            }
            if let response = responses.first {
                if case .negativeResponse(let code) = response.outcome {
                    trace("ECU \(response.responder.hexIdentifier) declined the read with code " + String(format: "0x%02X.", Int(code)))
                } else {
                    trace("ECU \(response.responder.hexIdentifier) delivered a complete \(response.payload.count)-byte ISO-TP payload.")
                }
            }
        } catch ELMResponseError.noData {
            trace("No module response frames were returned.")
        } catch ELMResponseError.incompleteTransport(let responder) {
            let error = ELMResponseError.incompleteTransport(responder: responder)
            trace(error.localizedDescription)
            if pcmReplyCapture != nil {
                // Leave the exchange closed and observe late notifications without merging them into the reply.
                try await Task.sleep(for: .milliseconds(200))
            }
        } catch let error as ELMResponseError {
            trace(error.localizedDescription)
        } catch {
            trace("The module response could not be decoded.")
        }
        return reply
    }

    private static func describePCMCapture(_ capture: AdapterReplyCapture, label: String) -> String {
        let sizes = capture.notificationSizes.map(String.init).joined(separator: ", ")
        let prompt = capture.promptOffset.map { "prompt at byte offset \($0)" } ?? "no prompt observed"
        var report = "\(label) Bluetooth trace: \(capture.totalBytes) bytes in \(capture.notificationCount) notifications"
        report += " (first sizes: [\(sizes)]), \(prompt), \(capture.trailingByteCount) bytes after prompt."
        if !capture.unpromptedBytes.isEmpty {
            let output = capture.unpromptedBytes.map { byte in
                if (0x20...0x7E).contains(byte) || [0x09, 0x0A, 0x0D].contains(byte) {
                    return String(UnicodeScalar(byte))
                }
                return String(format: "\\x%02X", Int(byte))
            }.joined()
            let label = "Unterminated adapter text (first \(capture.unpromptedBytes.count) bytes)"
            report += "\n" + traceLine(label, reply: output)
        }
        if !capture.trailingBytes.isEmpty {
            let preview = capture.trailingBytes.map { String(format: "%02X", Int($0)) }.joined(separator: " ")
            report += "\nTrailing bytes (up to 96): \(preview)"
        }
        return report
    }

    private static func endedEarly(_ reply: String, for request: DiagnosticRequest) -> Bool {
        do {
            _ = try ELMResponseParser.parse(reply, for: request)
            return false
        } catch ELMResponseError.incompleteTransport {
            return true
        } catch {
            return false
        }
    }

    private func configureModuleReceiveWindow(trace: (String) -> Void) async throws {
        guard try await selectModuleSetting("ATSTE8", optional: true, trace: trace) else {
            trace("The adapter declined the longer receive window. The scan uses default timing.")
            return
        }
        if try await selectModuleSetting("ATAT0", optional: true, trace: trace) {
            trace("The adapter accepted the longer receive window (about 930 ms nominal) with adaptive timing off.")
        } else {
            trace("The adapter accepted the longer receive limit (about 930 ms nominal). Adaptive timing remains at its default.")
        }
    }

    @discardableResult
    private func selectModuleSetting(_ command: String, optional: Bool, trace: (String) -> Void) async throws -> Bool {
        let reply = try await exchange(Array((command + "\r").utf8), timeout: .seconds(5))
        trace(Self.traceLine(command, reply: reply))
        let status = reply.split(whereSeparator: \.isNewline).map {
            $0.trimmingCharacters(in: .whitespaces).uppercased()
        }.filter { !$0.isEmpty && $0.filter { !$0.isWhitespace } != command }
        if status == ["OK"] { return true }
        if optional && status == ["?"] { return false }
        throw Failure.rejectedSetup(command)
    }

    private static func traceLine(_ label: String, reply: String) -> String {
        let lines = reply.split(whereSeparator: \.isNewline)
        return ([label + ":"] + lines.map { "  " + String($0) }).joined(separator: "\n")
    }

    private func configureAdapter(_ commands: [AdapterCommand]) async throws {
        for command in commands {
            let timeout: Duration = command == .reset ? .seconds(8) : .seconds(5)
            let reply = try await exchange(command.bytes, timeout: timeout)
            guard command.accepted(reply) else { throw Failure.rejectedSetup(command.rawValue) }
        }
    }

    func readAdapterProtocol() async throws -> String {
        guard case .ready = phase else { throw terminalFailure ?? Failure.notReady }
        return try await exchange(AdapterCommand.protocolNumber.bytes, timeout: .seconds(5))
    }

    func invalidate() {
        invalidate(because: .disconnected)
    }

    func didUpdateNotificationState(for characteristic: CBCharacteristic, error: Error?) {
        guard characteristic === receive, subscribed, !isInvalidated else { return }
        if let error {
            invalidate(because: .subscription(error.localizedDescription))
        } else if !receive.isNotifying {
            invalidate(because: .subscription("The notification channel is inactive."))
        } else if let subscription {
            self.subscription = nil
            cancelDeadline()
            subscription.resume()
        }
    }

    func didUpdateValue(for characteristic: CBCharacteristic, error: Error?) {
        guard characteristic === receive, subscribed, !isInvalidated else { return }
        if let error {
            invalidate(because: .invalidResponse(error.localizedDescription))
            return
        }
        guard let bytes = characteristic.value else { return }
        let activeWrite = active?.written == true
        guard activeWrite || pcmReplyCapture?.promptOffset != nil else { return }
        let notification = Array(bytes)
        pcmReplyCapture?.record(notification)
        guard activeWrite else { return }

        do {
            let replies = try framer.consume(notification).filter {
                !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
            guard !replies.isEmpty else { return }
            guard replies.count == 1, active?.reply == nil else {
                invalidate(because: .invalidResponse("The adapter returned multiple replies for one request."))
                return
            }
            active?.reply = replies[0]
            finishExchangeIfReady()
        } catch {
            invalidate(because: .invalidResponse("The response exceeded the framing limits or contained non-ASCII data."))
        }
    }

    func didWriteValue(for characteristic: CBCharacteristic, error: Error?) {
        guard characteristic === transmit, writeType == .withResponse, active?.written == true else { return }
        if let error {
            invalidate(because: .write(error.localizedDescription))
        } else {
            active?.acknowledged = true
            finishExchangeIfReady()
        }
    }

    func peripheralIsReadyToSendWriteWithoutResponse() {
        guard writeType == .withoutResponse else { return }
        writeActiveExchange()
    }

    private func subscribe() async throws {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                } else if peripheral.state != .connected {
                    continuation.resume(throwing: Failure.disconnected)
                } else {
                    subscribed = true
                    if receive.isNotifying {
                        continuation.resume()
                    } else {
                        subscription = continuation
                        armDeadline(.seconds(6), failure: .subscription("The adapter did not confirm notifications in time."))
                        peripheral.setNotifyValue(true, for: receive)
                    }
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.invalidate(because: .cancelled)
            }
        }
    }

    private func exchange(_ command: [UInt8], timeout: Duration) async throws -> String {
        let id = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                } else if let failure = terminalFailure {
                    continuation.resume(throwing: failure)
                } else if queue.count >= 32 {
                    continuation.resume(throwing: Failure.queueFull)
                } else {
                    queue.append(Exchange(
                        id: id,
                        bytes: Data(command),
                        command: String(decoding: command.dropLast(), as: UTF8.self),
                        timeout: timeout,
                        continuation: continuation
                    ))
                    startNextExchange()
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.cancelExchange(id)
            }
        }
    }

    private func startNextExchange() {
        guard active == nil, !queue.isEmpty, !isInvalidated else { return }
        let next = queue.removeFirst()
        framer.reset()
        active = next
        armDeadline(next.timeout, failure: .timeout(next.command))
        writeActiveExchange()
    }

    private func writeActiveExchange() {
        guard let active, !active.written else { return }
        guard peripheral.state == .connected else {
            invalidate(because: .disconnected)
            return
        }
        guard receive.isNotifying else {
            invalidate(because: .subscription("The notification channel is inactive."))
            return
        }
        guard active.bytes.count <= peripheral.maximumWriteValueLength(for: writeType) else {
            invalidate(because: .writeCapacity)
            return
        }
        if writeType == .withoutResponse && !peripheral.canSendWriteWithoutResponse {
            return
        }

        self.active?.written = true
        self.active?.acknowledged = writeType == .withoutResponse
        peripheral.writeValue(active.bytes, for: transmit, type: writeType)
    }

    private func finishExchangeIfReady() {
        guard let active, active.acknowledged, let reply = active.reply else { return }
        self.active = nil
        cancelDeadline()
        active.continuation.resume(returning: reply)
        startNextExchange()
    }

    private func cancelExchange(_ id: UUID) {
        if active?.id == id {
            invalidate(because: .cancelled)
        } else if let index = queue.firstIndex(where: { $0.id == id }) {
            queue.remove(at: index).continuation.resume(throwing: CancellationError())
        }
    }

    private func armDeadline(_ duration: Duration, failure: Failure) {
        cancelDeadline()
        deadline = Task { [weak self] in
            do {
                try await Task.sleep(for: duration)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            self?.invalidate(because: failure)
        }
    }

    private func cancelDeadline() {
        deadline?.cancel()
        deadline = nil
    }

    private func invalidate(because failure: Failure) {
        guard !isInvalidated else { return }
        phase = .invalidated(failure)
        cancelDeadline()
        framer.reset()

        let pending = queue
        let active = self.active
        let subscription = self.subscription
        queue.removeAll()
        self.active = nil
        self.subscription = nil

        // A timed-out link stays invalid even if a delayed ACK, prompt, or notification arrives.
        if subscribed && peripheral.state == .connected {
            peripheral.setNotifyValue(false, for: receive)
        }
        subscribed = false
        subscription?.resume(throwing: failure)
        active?.continuation.resume(throwing: failure)
        for entry in pending {
            entry.continuation.resume(throwing: failure)
        }
    }
}

import Foundation
import XCTest
@testable import DiagnosticsCore

final class HondaModuleReadTests: XCTestCase {
    func testAllowlistedReadsEncodeAndDecodeTheirDeclaredRecords() throws {
        let cases: [(HondaModuleRead, HondaModuleProbe, String, String, Int)] = [
            (.pcmIdentification, .powertrain, "222600", "18DAF111", 10),
            (.pcmRockerArmSwitches, .powertrain, "222612", "18DAF111", 54),
            (.pcmSameLengthControl, .powertrain, "222660", "18DAF111", 54),
            (.pcmKnock, .powertrain, "222662", "18DAF111", 54),
            (.pcmKnockCircuit, .powertrain, "222665", "18DAF111", 54),
            (.pcmCylinderKnockRetard, .powertrain, "222694", "18DAF111", 54),
            (.transmissionSolenoids, .transmission, "222220", "18DAF11D", 36),
            (.transmissionSwitches, .transmission, "222221", "18DAF11D", 36),
            (.transmissionLockupData, .transmission, "222240", "18DAF11D", 36)
        ]

        XCTAssertEqual(HondaModuleRead.allCases, cases.map { $0.0 })
        for (read, probe, command, responder, length) in cases {
            let request = DiagnosticRequest.hondaModuleRead(read)
            XCTAssertEqual(read.probe, probe)
            XCTAssertEqual(read.expectedBodyLength, length)
            XCTAssertEqual(ASCIIPromptFramer.encode(request), Array((command + "\r").utf8))

            let body = (0..<length).map { UInt8($0) }
            let payload = [0x62] + request.requestPayload.dropFirst() + body
            let rows = frames(for: payload, responder: responder)
            let reply = ([command] + rows + [">"]).joined(separator: "\r")
            let responses = try ELMResponseParser.parse(reply, for: request)

            XCTAssertEqual(responses.map(\.responder.hexIdentifier), [responder])
            XCTAssertEqual(responses.first?.payload, payload)
            XCTAssertEqual(responses.first?.outcome, .manufacturerData(body))
            XCTAssertEqual(ELMResponseParser.hondaReadBodyPrefix(reply: reply, for: read), body)
        }
    }

    func testAdditionalReadsReturnOnlyTheContiguousBodyPrefix() {
        let cases: [(HondaModuleRead, CANResponder, Int)] = [
            (.pcmKnockCircuit, .init(identifier: 0x18DAF111, width: .extended29Bit), 52),
            (.pcmCylinderKnockRetard, .init(identifier: 0x18DAF111, width: .extended29Bit), 52),
            (.transmissionLockupData, .init(identifier: 0x18DAF11D, width: .extended29Bit), 31)
        ]
        for (read, responder, receivedLength) in cases {
            let request = DiagnosticRequest.hondaModuleRead(read)
            let body = (0..<read.expectedBodyLength).map { UInt8($0 + 0x80) }
            let payload: [UInt8] = [0x62] + request.requestPayload.dropFirst() + body
            let rows = frames(for: payload, responder: responder.hexIdentifier)
            let incomplete = rows.dropLast().joined(separator: "\r") + "\r>"
            XCTAssertEqual(ELMResponseParser.hondaReadBodyPrefix(reply: incomplete, for: read),
                           Array(body.prefix(receivedLength)))
            XCTAssertThrowsError(try ELMResponseParser.parse(incomplete, for: request)) {
                XCTAssertEqual($0 as? ELMResponseError, .incompleteTransport(responder: responder))
            }
        }
    }

    func testBodyPrefixRejectsMismatchedOrBrokenTransfers() {
        let payload: [UInt8] = [0x62, 0x22, 0x40] + Array(repeating: 0xA5, count: 36)
        let rows = frames(for: payload, responder: "18DAF11D")
        let prefix = rows.prefix(3).joined(separator: "\r")
        let invalid = [
            prefix.replacingOccurrences(of: "18DAF11D", with: "18DAF111"),
            prefix.replacingOccurrences(of: "62 22 40", with: "62 22 20"),
            prefix.replacingOccurrences(of: "10 27", with: "10 28"),
            [rows[0], rows[2], rows[1]].joined(separator: "\r"),
            prefix + "\rNO DATA",
            "18DAF11D 03 7F 22 78\r" + prefix
        ]
        for reply in invalid {
            XCTAssertNil(ELMResponseParser.hondaReadBodyPrefix(reply: reply + "\r>", for: .transmissionLockupData), reply)
        }
    }

    func testRejectsWrongBodyLengthDIDServiceAndResponder() {
        let request = DiagnosticRequest.hondaModuleRead(.pcmIdentification)
        let pcm = CANResponder(identifier: 0x18DAF111, width: .extended29Bit)
        let other = CANResponder(identifier: 0x18DAF11D, width: .extended29Bit)
        let body = (0..<10).map { UInt8($0) }
        let cases: [([UInt8], CANResponder, ELMResponseError)] = [
            ([0x62, 0x26, 0x00] + body.dropLast(), pcm, .invalidManufacturerData(responder: pcm)),
            ([0x62, 0x26, 0x00] + body + [0x55], pcm, .invalidManufacturerData(responder: pcm)),
            ([0x62, 0x26, 0x61] + body, pcm, .unexpectedResponse(responder: pcm)),
            ([0x61, 0x26, 0x00] + body, pcm, .unexpectedResponse(responder: pcm)),
            ([0x62, 0x26, 0x00] + body, other, .unexpectedResponder(expected: "18DAF111", received: other))
        ]

        for (payload, responder, expected) in cases {
            let reply = frames(for: payload, responder: responder.hexIdentifier).joined(separator: "\r")
            XCTAssertThrowsError(try ELMResponseParser.parse(reply, for: request), reply) {
                XCTAssertEqual($0 as? ELMResponseError, expected)
            }
        }
    }

    func testPCMKnockTailMustComeFromTheExpectedResponder() throws {
        let request = DiagnosticRequest.hondaModuleRead(.pcmKnock)
        let expectedResponder = "18DAF111"
        let body = (0..<52).map { UInt8($0) } + [0xA1, 0xB2]
        let payload: [UInt8] = [0x62, 0x26, 0x62] + body
        let prefix = frames(for: payload, responder: expectedResponder).dropLast().joined(separator: "\r")

        let wrongResponder = CANResponder(identifier: 0x18DAF11D, width: .extended29Bit)
        XCTAssertThrowsError(try ELMResponseParser.parse(prefix + "\r18DAF11D28A1B2\r>", for: request)) {
            XCTAssertEqual($0 as? ELMResponseError, .unexpectedResponder(expected: expectedResponder, received: wrongResponder))
        }

        let responses = try ELMResponseParser.parse(prefix + "\r18DAF11128A1B2\r>", for: request)
        XCTAssertEqual(responses.first?.payload, payload)
        XCTAssertEqual(responses.first?.outcome, .manufacturerData(body))
    }

    func testIncompleteSameLengthControlCannotMaterializeARecord() {
        let request = DiagnosticRequest.hondaModuleRead(.pcmSameLengthControl)
        let pcm = CANResponder(identifier: 0x18DAF111, width: .extended29Bit)
        let payload: [UInt8] = [0x62, 0x26, 0x60] + Array(repeating: 0x12, count: 54)
        let rows = frames(for: payload, responder: pcm.hexIdentifier)
        let incomplete = rows.dropLast().joined(separator: "\r")
        var didReport = false

        XCTAssertEqual(rows.count, 9)
        XCTAssertThrowsError(try ELMResponseParser.parse(incomplete, for: request) { responder, received, declared in
            didReport = true
            XCTAssertEqual(responder, pcm)
            XCTAssertEqual(received, 55)
            XCTAssertEqual(declared, 57)
        }) {
            XCTAssertEqual($0 as? ELMResponseError, .incompleteTransport(responder: pcm))
        }
        XCTAssertTrue(didReport)
    }

    func testPreservesAReadServiceNegativeReply() throws {
        let request = DiagnosticRequest.hondaModuleRead(.transmissionSwitches)
        let reply = "18DAF11D 03 7F 22 31\r>"
        let response = try XCTUnwrap(ELMResponseParser.parse(reply, for: request).first)
        XCTAssertEqual(response.outcome, .negativeResponse(code: 0x31))
    }

    func testMatchesOnlyTheCompleteIdentificationForTheOilWarningProfile() {
        let payload: [UInt8] = [0x62, 0x26, 0x00, 0x40, 0x10, 0x20, 0x00, 0x01] + Array(repeating: 0, count: 5)
        let pcm = "18DAF111"
        let rows = frames(for: payload, responder: pcm)
        XCTAssertTrue(ELMResponseParser.matchesMDXOilWarningPCM(identificationReply: rows.joined(separator: "\r")))

        var otherPCM = payload
        otherPCM[5] = 0x30
        let otherRows = frames(for: otherPCM, responder: pcm)
        XCTAssertFalse(ELMResponseParser.matchesMDXOilWarningPCM(identificationReply: otherRows.joined(separator: "\r")))
        let wrongECU = frames(for: payload, responder: "18DAF11D")
        XCTAssertFalse(ELMResponseParser.matchesMDXOilWarningPCM(identificationReply: wrongECU.joined(separator: "\r")))
        XCTAssertFalse(ELMResponseParser.matchesMDXOilWarningPCM(identificationReply: rows[0]))
    }

    func testReportsOnlyTheRawPCMBitFromCompleteOrContiguousInitialFrames() {
        let bitCases: [(bodyByte: UInt8, expectedBit: UInt8)] = [(0xEF, 0), (0x30, 1)]
        let request = DiagnosticRequest.hondaData(.powertrain)
        let pcm = CANResponder(identifier: 0x18DAF111, width: .extended29Bit)
        for (bodyByte, expectedBit) in bitCases {
            var payload: [UInt8] = [0x62, 0x26, 0x61] + Array(repeating: 0xFF, count: 54)
            payload[18] = bodyByte
            let rows = frames(for: payload, responder: pcm.hexIdentifier)
            let partialReply = rows.prefix(3).joined(separator: "\r") + "\r>"
            let longPartial = rows.dropLast().joined(separator: "\r") + "\r>"
            let completeReply = rows.joined(separator: "\r") + "\r>"
            for reply in [partialReply, longPartial, completeReply] {
                XCTAssertEqual(ELMResponseParser.pcmOilPressureSwitchCandidateBit(reply: reply), expectedBit)
            }

            XCTAssertThrowsError(try ELMResponseParser.parse(partialReply, for: request)) {
                XCTAssertEqual($0 as? ELMResponseError, .incompleteTransport(responder: pcm))
            }
        }
    }

    func testRejectsPCMBitEvidenceWithoutAMatchingValidatedInitialSequence() {
        let payload: [UInt8] = [0x62, 0x26, 0x61] + Array(repeating: 0x10, count: 54)
        let rows = frames(for: payload, responder: "18DAF111")
        let partialReply = rows.prefix(3).joined(separator: "\r")
        let invalidReplies = [
            rows.prefix(2).joined(separator: "\r"),
            partialReply.replacingOccurrences(of: "18DAF111", with: "18DAF11D"),
            partialReply.replacingOccurrences(of: "62 26 61", with: "62 26 60"),
            partialReply.replacingOccurrences(of: "62 26 61", with: "61 26 61"),
            partialReply.replacingOccurrences(of: "10 39", with: "10 38"),
            [rows[0], rows[2], rows[1]].joined(separator: "\r"),
            [rows[0], rows[1], String(rows[2].dropLast())].joined(separator: "\r"),
            partialReply + "\rNO DATA",
            "18DAF111 03 7F 22 78\r" + partialReply,
            rows.joined(separator: "\r") + "\r" + partialReply,
            "18DAF111 03 7F 22 31"
        ]
        for reply in invalidReplies {
            XCTAssertNil(ELMResponseParser.pcmOilPressureSwitchCandidateBit(reply: reply + "\r>"), reply)
        }
    }

    func testKnockReferenceReadsCapturedFieldValuesFromAnIncomplete55ByteSequence() throws {
        // Replay the observed three fields and frame count with synthetic filler.
        var body = Array(repeating: UInt8(0xA5), count: 54)
        body[7] = 0
        body[8] = 0
        body[10] = 0x35
        let rows = frames(for: [0x62, 0x26, 0x62] + body, responder: "18DAF111")
        let reply = rows.dropLast().joined(separator: "\r") + "\r>"
        let readings = try XCTUnwrap(ELMResponseParser.pcmKnockReferenceReadings(reply: reply))

        XCTAssertEqual(readings.advanceDegrees, 0)
        XCTAssertEqual(readings.retardDegrees, 0)
        XCTAssertEqual(readings.controlFactor, 0.4140625)
        XCTAssertEqual(readings.receivedPayloadBytes, 55)
        XCTAssertTrue(readings.isPartial)

        let pcm = CANResponder(identifier: 0x18DAF111, width: .extended29Bit)
        XCTAssertThrowsError(try ELMResponseParser.parse(reply, for: .hondaModuleRead(.pcmKnock))) {
            XCTAssertEqual($0 as? ELMResponseError, .incompleteTransport(responder: pcm))
        }
    }

    func testKnockReferenceScalesNonzeroFieldsAndIdentifiesACompleteRecord() throws {
        var body = Array(repeating: UInt8(0xA5), count: 54)
        body[7] = 25
        body[8] = 7
        body[10] = 96
        let rows = frames(for: [0x62, 0x26, 0x62] + body, responder: "18DAF111")

        for (capture, expectedBytes) in [(Array(rows.prefix(3)), 20), (rows, 57)] {
            let readings = try XCTUnwrap(ELMResponseParser.pcmKnockReferenceReadings(reply: capture.joined(separator: "\r")))
            XCTAssertEqual(readings.advanceDegrees, 5.85, accuracy: 0.000_001)
            XCTAssertEqual(readings.retardDegrees, 3.5)
            XCTAssertEqual(readings.controlFactor, 0.75)
            XCTAssertEqual(readings.receivedPayloadBytes, expectedBytes)
            XCTAssertEqual(readings.isPartial, expectedBytes < 57)
        }
    }

    func testRejectsKnockFieldsOutsideAValidatedPCMSequence() {
        let payload: [UInt8] = [0x62, 0x26, 0x62] + Array(repeating: 0x21, count: 54)
        let rows = frames(for: payload, responder: "18DAF111")
        let prefix = rows.prefix(3).joined(separator: "\r")
        let invalidReplies = [
            rows.prefix(2).joined(separator: "\r"),
            prefix.replacingOccurrences(of: "18DAF111", with: "18DAF11D"),
            prefix.replacingOccurrences(of: "62 26 62", with: "62 26 61"),
            prefix.replacingOccurrences(of: "62 26 62", with: "61 26 62"),
            prefix.replacingOccurrences(of: "10 39", with: "10 38"),
            [rows[0], rows[2], rows[1]].joined(separator: "\r"),
            prefix + "\rCAN ERROR"
        ]
        for reply in invalidReplies {
            XCTAssertNil(ELMResponseParser.pcmKnockReferenceReadings(reply: reply + "\r>"), reply)
        }
    }

    func testGroupedPCMReadRequiresBothDIDsAndReturnsOnlyTheKnockBody() throws {
        let request = DiagnosticRequest.hondaPCMKnockAndIdentification
        XCTAssertEqual(ASCIIPromptFramer.encode(request), Array("2226622600\r".utf8))

        let rows = frames(for: groupedPayload, responder: "18DAF111")
        XCTAssertEqual(rows.count, 10)
        XCTAssertEqual(rows[8], "18DAF111 28 34 35 26 00 40 10 20")
        let reply = (["2226622600"] + rows + [">"]).joined(separator: "\r")
        let response = try XCTUnwrap(ELMResponseParser.parse(reply, for: request).first)
        XCTAssertEqual(response.responder.hexIdentifier, "18DAF111")
        XCTAssertEqual(response.payload, groupedPayload)
        XCTAssertEqual(response.payload.count, 69)
        XCTAssertEqual(response.outcome, .manufacturerData(groupedKnockBody))
        XCTAssertEqual(ELMResponseParser.pcmGroupedKnockRecord(reply: reply),
                       HondaPCMGroupedKnockRecord(body: groupedKnockBody, isCompleteTransfer: true))
    }

    func testGroupedPCMReadCanRecoverKnockFromFrame28WithPriorConfirmedIdentification() {
        let request = DiagnosticRequest.hondaPCMKnockAndIdentification
        let pcm = CANResponder(identifier: 0x18DAF111, width: .extended29Bit)
        let rows = frames(for: groupedPayload, responder: pcm.hexIdentifier)
        let reply = rows.dropLast().joined(separator: "\r") + "\r>"
        let endingOnFrame27 = rows.prefix(8).joined(separator: "\r") + "\r>"
        let prior = groupedIdentificationReply()

        XCTAssertEqual(ELMResponseParser.pcmGroupedKnockRecord(reply: reply, identificationReply: prior),
                       HondaPCMGroupedKnockRecord(body: groupedKnockBody, isCompleteTransfer: false))
        XCTAssertNil(ELMResponseParser.pcmGroupedKnockRecord(reply: reply))
        XCTAssertNil(ELMResponseParser.pcmGroupedKnockRecord(reply: reply, identificationReply: "NO DATA"))
        XCTAssertNil(ELMResponseParser.pcmGroupedKnockRecord(reply: endingOnFrame27, identificationReply: prior))

        XCTAssertThrowsError(try ELMResponseParser.parse(reply, for: request) { _, received, declared in
            XCTAssertEqual(received, 62)
            XCTAssertEqual(declared, 69)
        }) {
            XCTAssertEqual($0 as? ELMResponseError, .incompleteTransport(responder: pcm))
        }
    }

    func testGroupedPCMReadRejectsWrongLengthDIDIdentityAndResponder() {
        let request = DiagnosticRequest.hondaPCMKnockAndIdentification
        let pcm = CANResponder(identifier: 0x18DAF111, width: .extended29Bit)
        let other = CANResponder(identifier: 0x18DAF11D, width: .extended29Bit)
        var unexpectedDID = groupedPayload
        unexpectedDID[58] = 0x01
        var unexpectedIdentity = groupedPayload
        unexpectedIdentity[63] = 0x02
        let cases: [([UInt8], CANResponder, ELMResponseError)] = [
            (Array(groupedPayload.dropLast()), pcm, .invalidManufacturerData(responder: pcm)),
            (unexpectedDID, pcm, .unexpectedResponse(responder: pcm)),
            (unexpectedIdentity, pcm, .unexpectedResponse(responder: pcm)),
            (groupedPayload, other, .unexpectedResponder(expected: "18DAF111", received: other))
        ]
        for (payload, responder, expected) in cases {
            let reply = frames(for: payload, responder: responder.hexIdentifier).joined(separator: "\r")
            XCTAssertThrowsError(try ELMResponseParser.parse(reply, for: request)) {
                XCTAssertEqual($0 as? ELMResponseError, expected)
            }
            XCTAssertNil(ELMResponseParser.pcmGroupedKnockRecord(reply: reply))
            XCTAssertNil(ELMResponseParser.pcmGroupedKnockRecord(reply: reply, identificationReply: groupedIdentificationReply()))
        }

        var unexpectedPrefix = groupedPayload
        unexpectedPrefix[61] = 0x21
        let mismatched = frames(for: unexpectedPrefix, responder: pcm.hexIdentifier).dropLast().joined(separator: "\r")
        XCTAssertNil(ELMResponseParser.pcmGroupedKnockRecord(reply: mismatched, identificationReply: groupedIdentificationReply()))

        var wrongPriorIdentity = groupedIdentityBody
        wrongPriorIdentity[4] = 0x02
        let wrongPrior = frames(for: [0x62, 0x26, 0x00] + wrongPriorIdentity, responder: pcm.hexIdentifier)
            .joined(separator: "\r")
        let partial = frames(for: groupedPayload, responder: pcm.hexIdentifier).dropLast().joined(separator: "\r")
        XCTAssertNil(ELMResponseParser.pcmGroupedKnockRecord(reply: partial, identificationReply: wrongPrior))
    }

    func testGroupedPCMReadPreservesNegativeResponse() throws {
        let reply = "18DAF111 03 7F 22 13\r>"
        let answers = try ELMResponseParser.parse(reply, for: .hondaPCMKnockAndIdentification)
        XCTAssertEqual(answers.first?.outcome, .negativeResponse(code: 0x13))
        XCTAssertNil(ELMResponseParser.pcmGroupedKnockRecord(reply: reply))
    }

    private let groupedIdentityBody: [UInt8] = [0x40, 0x10, 0x20, 0x00, 0x01, 0xA5, 0xA6, 0xA7, 0xA8, 0xA9]

    private var groupedKnockBody: [UInt8] { (0..<54).map { UInt8($0) } }

    private var groupedPayload: [UInt8] {
        [0x62, 0x26, 0x62] + groupedKnockBody + [0x26, 0x00] + groupedIdentityBody
    }

    private func groupedIdentificationReply() -> String {
        frames(for: [0x62, 0x26, 0x00] + groupedIdentityBody, responder: "18DAF111").joined(separator: "\r")
    }

    private func frames(for payload: [UInt8], responder: String) -> [String] {
        let first = [UInt8(0x10), UInt8(payload.count)] + payload.prefix(6)
        let remaining = stride(from: 6, to: payload.count, by: 7).enumerated().map { sequence, start in
            let data = payload[start...].prefix(7)
            let padding = Array(repeating: UInt8(0x55), count: 7 - data.count)
            return [0x21 + UInt8(sequence)] + data + padding
        }
        return ([first] + remaining).map { row in
            responder + " " + row.map { String(format: "%02X", Int($0)) }.joined(separator: " ")
        }
    }
}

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
            (.transmissionSolenoids, .transmission, "222220", "18DAF11D", 36),
            (.transmissionSwitches, .transmission, "222221", "18DAF11D", 36)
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

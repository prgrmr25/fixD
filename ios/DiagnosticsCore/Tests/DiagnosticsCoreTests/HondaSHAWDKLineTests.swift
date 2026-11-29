import XCTest
@testable import DiagnosticsCore

final class HondaSHAWDKLineTests: XCTestCase {
    func testDIAGHWakeCandidateUsesAnIndependentZeroSumChecksum() {
        let packet = HondaSHAWDKLine.wakePacket
        XCTAssertEqual(packet, [0xFE, 0x04, 0x91, 0x6D])
        XCTAssertEqual(HondaSHAWDKLine.wakePacketHex, "FE 04 91 6D")
        XCTAssertEqual(packet.reduce(0, &+), 0)
        XCTAssertEqual(packet.dropLast().reduce(0, &+), 0x93)
    }

    func testWakeCaptureValidatesSyntheticFrameWithOrWithoutEcho() {
        // The second packet is synthetic. These assertions only check framing.
        XCTAssertEqual(HondaSHAWDKLine.assessWakeCapture("02 04 80 7A"), .framedResponse)
        XCTAssertEqual(HondaSHAWDKLine.assessWakeCapture("fe04916d\n0204807a"), .framedResponse)
        XCTAssertEqual(HondaSHAWDKLine.assessWakeCapture("FE 04 91 6D"), .wakeEchoOnly)
        XCTAssertEqual(HondaSHAWDKLine.assessWakeCapture("FE04916D FE04916D"), .wakeEchoOnly)
    }

    func testWakeCaptureRejectsMalformedIncompleteAndInvalidFrames() {
        XCTAssertEqual(HondaSHAWDKLine.assessWakeCapture(" \r\n"), .noCapture)
        XCTAssertEqual(HondaSHAWDKLine.assessWakeCapture("FE 04 91 G6"), .malformedHex)
        XCTAssertEqual(HondaSHAWDKLine.assessWakeCapture("02 0 4 80 7A"), .malformedHex)
        XCTAssertEqual(HondaSHAWDKLine.assessWakeCapture("FE 04 91 6D 02"), .incompleteFrame)
        XCTAssertEqual(HondaSHAWDKLine.assessWakeCapture("02 04 80 7A 00"), .incompleteFrame)
        XCTAssertEqual(HondaSHAWDKLine.assessWakeCapture("02 04 80 7B"), .invalidChecksum)
        XCTAssertEqual(HondaSHAWDKLine.assessWakeCapture("86 F1 10 41 00 BE 1B 30 13 E4"), .incompleteFrame)
    }

    func testRecognizesOnlyForcedFastInitInProtocolReply() {
        XCTAssertTrue(HondaSHAWDKLine.confirmsForcedFastInit(" AT DPN\r5\r>"))
        for reply in ["A5", "7", "OK", "?", "5\r7", "5>>"] {
            XCTAssertFalse(HondaSHAWDKLine.confirmsForcedFastInit(reply), reply)
        }
    }

    func testRecognizesOnlyChecksummedKWPMode01Replies() {
        let reply = "0100\rBUS INIT: ...OK 86 F1 10 41 00 BE 1B 30 13 E4\r86F11841008818001080\r>"
        XCTAssertEqual(HondaSHAWDKLine.classifyStandardReply(reply), .validResponse)
        XCTAssertEqual(HondaSHAWDKLine.classifyStandardReply("80F110064100BE1B3013E4"), .validResponse)
        for invalid in ["86F1104100BE1B3013E5", "86F110410CBE1B3013F0", "18DAF111064100BFBFA013",
                        "4100BE1B3013", "86F1104100BE1B3013E4\rNO DATA", "FE04916D"] {
            XCTAssertEqual(HondaSHAWDKLine.classifyStandardReply(invalid), .unrecognized, invalid)
        }
    }

    func testDistinguishesSilenceFromStandardInitializationFailure() {
        XCTAssertEqual(HondaSHAWDKLine.classifyStandardReply("0100\rBUS INIT: ...OK\rNO DATA\r>"), .noData)
        XCTAssertEqual(HondaSHAWDKLine.classifyStandardReply("BUS INIT: ...ERROR"), .initializationFailed)
        XCTAssertEqual(HondaSHAWDKLine.classifyStandardReply("UNABLE TO CONNECT"), .initializationFailed)
        XCTAssertEqual(HondaSHAWDKLine.classifyStandardReply("OK"), .unrecognized)
        XCTAssertEqual(HondaSHAWDKLine.classifyStandardReply("ERROR"), .unrecognized)
        let splitFailure = "0100\rBUS INIT: \rERROR\r>"
        XCTAssertEqual(HondaSHAWDKLine.assessStandardProbe(reply: splitFailure, protocolAfterRead: "5"), .initializationFailed)
        XCTAssertEqual(HondaSHAWDKLine.assessStandardProbe(reply: splitFailure, protocolAfterRead: "7"), .protocolUnconfirmed)
        XCTAssertEqual(HondaSHAWDKLine.classifyStandardReply("BUS INIT: ...\rERROR\r>"), .initializationFailed)
    }

    func testVerifiesTheProbeUsingBothThePostReadProtocolAndTheResponse() {
        let kwpReply = "86F1104100BE1B3013E4"
        let canReply = "18DAF111064100BFBFA013"
        XCTAssertEqual(HondaSHAWDKLine.assessStandardProbe(reply: kwpReply, protocolAfterRead: "5"), .validResponse)
        XCTAssertEqual(HondaSHAWDKLine.assessStandardProbe(reply: kwpReply, protocolAfterRead: "7"), .protocolUnconfirmed)
        XCTAssertEqual(HondaSHAWDKLine.assessStandardProbe(reply: kwpReply, protocolAfterRead: "A5"), .protocolUnconfirmed)
        XCTAssertEqual(
            HondaSHAWDKLine.assessStandardProbe(reply: canReply, protocolAfterRead: "5"),
            .canResponse(responders: ["18DAF111"])
        )
        XCTAssertEqual(HondaSHAWDKLine.assessStandardProbe(reply: "NO DATA", protocolAfterRead: "7"), .protocolUnconfirmed)
        XCTAssertEqual(HondaSHAWDKLine.assessStandardProbe(reply: "NO DATA", protocolAfterRead: "5"), .noData)
    }
}

import XCTest
@testable import DiagnosticsCore

final class PCMReplyRecoveryReadTests: XCTestCase {
    func testUsesOnlyTheFixedPaddedAdapterCommands() {
        let cases: [(PCMReplyRecoveryRead, String, DiagnosticRequest)] = [
            (.rawIdentification, "0322260000000000", .hondaModuleRead(.pcmIdentification)),
            (.rawKnock, "0322266200000000", .hondaModuleRead(.pcmKnock))
        ]
        XCTAssertEqual(PCMReplyRecoveryRead.allCases, cases.map { $0.0 })
        for (read, command, request) in cases {
            XCTAssertEqual(read.command, command)
            XCTAssertEqual(read.bytes, Array((command + "\r").utf8))
            XCTAssertEqual(read.request, request)
        }
    }

    func testPaddedRawKnockRequiresFrame28ForACompleteRecord() throws {
        let read = PCMReplyRecoveryRead.rawKnock
        let pcm = CANResponder(identifier: 0x18DAF111, width: .extended29Bit)
        let frames = [
            "18DAF1111039622662000102",
            "18DAF1112103040506070809",
            "18DAF111220A0B0C0D0E0F10",
            "18DAF1112311121314151617",
            "18DAF1112418191A1B1C1D1E",
            "18DAF111251F202122232425",
            "18DAF11126262728292A2B2C",
            "18DAF111272D2E2F30313233",
            "18DAF1112834355555555555"
        ]

        let exactReply = (["0322266200000000"] + frames + [">"]).joined(separator: "\r")
        let response = try XCTUnwrap(
            ELMResponseParser.parse(read.replyForParsing(exactReply), for: read.request).first
        )
        XCTAssertEqual(response.responder, pcm)
        XCTAssertEqual(response.payload.count, 57)
        XCTAssertEqual(response.outcome, .manufacturerData((0..<54).map { UInt8($0) }))

        let shortFinalFrame = (frames.dropLast() + ["18DAF111283435"]).joined(separator: "\r")
        let shortFinalResponse = try ELMResponseParser.parse(
            read.replyForParsing(shortFinalFrame), for: read.request
        ).first
        XCTAssertEqual(shortFinalResponse, response)

        let incomplete = (["0322266200000000"] + frames.dropLast() + [">"]).joined(separator: "\r")
        XCTAssertThrowsError(try ELMResponseParser.parse(read.replyForParsing(incomplete), for: read.request)) {
            XCTAssertEqual($0 as? ELMResponseError, .incompleteTransport(responder: pcm))
        }
    }

    func testRawIdentificationParsesAsTheOriginalRead() throws {
        let read = PCMReplyRecoveryRead.rawIdentification
        let reply = "03 22 26 00 00 00 00 00\r18DAF111 10 0D 62 26 00 00 01 02\r18DAF111 21 03 04 05 06 07 08 09\r>"
        let response = try XCTUnwrap(
            ELMResponseParser.parse(read.replyForParsing(reply), for: read.request).first
        )
        XCTAssertEqual(response.outcome, .manufacturerData((0..<10).map { UInt8($0) }))
    }

    func testStripsOnlyTheExactAlternateEchoAndLeavesStatusesAndRowsIntact() {
        let read = PCMReplyRecoveryRead.rawKnock
        let reply = "\r\t03 22 26 62 00 00 00 00\r\n18 DA F1 11 03 7F 22 31\nNO DATA\r>"
        XCTAssertEqual(read.replyForParsing(reply), "\r18 DA F1 11 03 7F 22 31\nNO DATA\r>")

        let otherLines = "222662\r03222662\r03222662000000000\r0322266200000000 extra\r?"
        XCTAssertEqual(read.replyForParsing(otherLines), otherLines)

        let statuses: [(String, ELMResponseError)] = [("NO DATA", .noData), ("?", .adapterStatus("?"))]
        for (status, expected) in statuses {
            let statusReply = read.command + "\r" + status + "\r>"
            XCTAssertThrowsError(try ELMResponseParser.parse(read.replyForParsing(statusReply), for: read.request)) {
                XCTAssertEqual($0 as? ELMResponseError, expected)
            }
        }
    }
}

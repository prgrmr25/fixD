import XCTest
@testable import DiagnosticsCore

final class ELMFormattedCANReplyTests: XCTestCase {
    private let replyLines = [
        "039",
        "0: 62 26 62 01 02 03",
        "1: 04 05 06 07 08 09 0A",
        "2: 0B 0C 0D 0E 0F 10 11",
        "3: 12 13 14 15 16 17 18",
        "4: 19 1A 1B 1C 1D 1E 1F",
        "5: 20 21 22 23 24 25 26",
        "6: 27 28 29 2A 2B 2C 2D",
        "7: 2E 2F 30 31 32 33 34",
        "8: 35 36",
    ]

    func testCompleteSpacedAndCompactRepliesReturnTheSameBody() {
        let spaced = "\r\n" + replyLines.joined(separator: "\r\n") + "\r\n>\r\n"
        let compact = replyLines.map { $0.filter { !$0.isWhitespace }.lowercased() }.joined(separator: "\r")
        let expected = (1...54).map { UInt8($0) }

        XCTAssertEqual(ELMFormattedCANReply.hondaKnockBody(reply: spaced), expected)
        XCTAssertEqual(ELMFormattedCANReply.hondaKnockBody(reply: compact), expected)
    }

    func testRequiresTheFinalTwoBytesWithoutPadding() {
        let missing = replyLines.dropLast().joined(separator: "\r") + "\r>"
        XCTAssertNil(ELMFormattedCANReply.hondaKnockBody(reply: missing))

        for terminalSegment in ["8: 35", "8: 35 36 00"] {
            var lines = replyLines
            lines[9] = terminalSegment
            XCTAssertNil(ELMFormattedCANReply.hondaKnockBody(reply: lines.joined(separator: "\r")))
        }
    }

    func testRejectsReorderedAndDuplicatedSegments() {
        var reordered = replyLines
        reordered.swapAt(2, 3)
        XCTAssertNil(ELMFormattedCANReply.hondaKnockBody(reply: reordered.joined(separator: "\r")))

        var duplicated = replyLines
        duplicated[3] = duplicated[2]
        XCTAssertNil(ELMFormattedCANReply.hondaKnockBody(reply: duplicated.joined(separator: "\r")))
    }

    func testRejectsWrongLengthIdentifierAndMalformedBytes() {
        let replacements = [
            (0, "038"),
            (1, "0: 62 26 61 01 02 03"),
            (3, "2: 0B 0C 0D 0E 0F +1 11"),
            (4, "3: 12 13 14 15 16 17 １８"),
        ]
        for (index, replacement) in replacements {
            var malformed = replyLines
            malformed[index] = replacement
            XCTAssertNil(ELMFormattedCANReply.hondaKnockBody(reply: malformed.joined(separator: "\r")))
        }
    }

    func testRejectsAdapterStatusAndAdditionalReplies() {
        let reply = replyLines.joined(separator: "\r")
        for unexpected in ["NO DATA", "BUFFER FULL", "?", "222662", "FC: 30 00 00"] {
            XCTAssertNil(ELMFormattedCANReply.hondaKnockBody(reply: unexpected + "\r" + reply + "\r>"))
        }
        XCTAssertNil(ELMFormattedCANReply.hondaKnockBody(reply: reply + "\r>\r" + reply + "\r>"))
    }
}

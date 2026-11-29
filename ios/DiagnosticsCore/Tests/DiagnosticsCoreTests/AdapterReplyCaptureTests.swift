import XCTest
@testable import DiagnosticsCore

final class AdapterReplyCaptureTests: XCTestCase {
    func testCountsFragmentsWithoutAPromptAndIgnoresEmptyNotifications() {
        var capture = AdapterReplyCapture()
        capture.record([])
        capture.record(Array("18DA".utf8))
        capture.record([])
        capture.record(Array("F111\r".utf8))

        XCTAssertEqual(capture.notificationSizes, [4, 5])
        XCTAssertEqual(capture.notificationCount, 2)
        XCTAssertEqual(capture.totalBytes, 9)
        XCTAssertNil(capture.promptOffset)
        XCTAssertEqual(capture.unpromptedBytes, Array("18DAF111\r".utf8))
        XCTAssertEqual(capture.trailingByteCount, 0)
        XCTAssertEqual(capture.trailingBytes, [])
    }

    func testCapturesDataAfterTheFirstPromptInSameAndLaterNotifications() {
        var capture = AdapterReplyCapture()
        capture.record(Array("A\r".utf8))
        capture.record(Array("B\r>28".utf8))
        capture.record([])
        capture.record(Array("AB\r>".utf8))

        XCTAssertEqual(capture.notificationSizes, [2, 5, 4])
        XCTAssertEqual(capture.notificationCount, 3)
        XCTAssertEqual(capture.totalBytes, 11)
        XCTAssertEqual(capture.promptOffset, 4)
        XCTAssertTrue(capture.unpromptedBytes.isEmpty)
        XCTAssertEqual(capture.trailingByteCount, 6)
        XCTAssertEqual(capture.trailingBytes, Array("28AB\r>".utf8))
    }

    func testRetainsUnterminatedOutputWithTheFieldNotificationSizes() {
        // Synthetic bytes exercise the field report's 14 full notifications and final fragment.
        let bytes = (0..<293).map { UInt8(0x30 + ($0 % 10)) }
        var capture = AdapterReplyCapture()
        for start in stride(from: 0, to: bytes.count, by: 20) {
            capture.record(Array(bytes[start..<min(start + 20, bytes.count)]))
        }
        XCTAssertEqual(capture.unpromptedBytes, bytes)
        XCTAssertEqual(capture.totalBytes, 293)
        XCTAssertEqual(capture.notificationCount, 15)
        XCTAssertNil(capture.promptOffset)

        let remainder = Array(repeating: UInt8(0x41), count: 400)
        capture.record(remainder)
        XCTAssertEqual(capture.totalBytes, 693)
        XCTAssertEqual(capture.unpromptedBytes, Array((bytes + remainder).prefix(512)))
    }

    func testCountsAllNotificationsAndTrailingBytesBeyondStoredLimits() {
        var capture = AdapterReplyCapture()
        for _ in 0..<33 {
            capture.record([0x30])
        }
        capture.record([0x3E])
        XCTAssertEqual(capture.trailingByteCount, 0)

        let firstTrailing = (0..<40).map { UInt8($0) }
        let moreTrailing = (40..<100).map { UInt8($0) }
        capture.record(firstTrailing)
        capture.record(moreTrailing)
        capture.record([0xFF, 0x00])

        XCTAssertEqual(capture.notificationSizes, Array(repeating: 1, count: 32))
        XCTAssertEqual(capture.notificationCount, 37)
        XCTAssertEqual(capture.totalBytes, 136)
        XCTAssertEqual(capture.promptOffset, 33)
        XCTAssertEqual(capture.trailingByteCount, 102)
        XCTAssertEqual(capture.trailingBytes, (0..<96).map { UInt8($0) })
    }
}

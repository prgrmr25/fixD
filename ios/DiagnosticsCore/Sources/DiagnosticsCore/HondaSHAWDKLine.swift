import Foundation

/// Honda's legacy research profile and the separate standard K-line compatibility check.
public enum HondaSHAWDKLine {
    /// DIAG-H wake candidate from the legacy Honda profile. This requires a verified
    /// raw K-line transport and is never encoded as an ELM diagnostic request.
    public static let wakePacket: [UInt8] = {
        let prefix: [UInt8] = [0xFE, 0x04, 0x91]
        return prefix + [0 &- prefix.reduce(0, &+)]
    }()

    public static var wakePacketHex: String {
        wakePacket.map { String(format: "%02X", Int($0)) }.joined(separator: " ")
    }

    public enum WakeCapture: Equatable, Sendable {
        case noCapture
        case malformedHex
        case wakeEchoOnly
        case incompleteFrame
        case invalidChecksum
        case framedResponse
    }

    /// Validates one captured DIAG-H frame after removing an optional copy of the wake packet.
    /// A well-formed frame alone does not identify its sender or establish a running session.
    public static func assessWakeCapture(_ rawHex: String) -> WakeCapture {
        // A DIAG-H frame can contain up to 255 bytes, plus four bytes of wake echo.
        guard rawHex.utf8.count <= 4096 else { return .malformedHex }
        let groups = rawHex.split(whereSeparator: \.isWhitespace)
        guard !groups.isEmpty else { return .noCapture }
        var captured: [UInt8] = []
        for group in groups {
            guard let bytes = decodeHexBytes(group) else { return .malformedHex }
            captured.append(contentsOf: bytes)
        }

        let echoLength = captured.starts(with: wakePacket) ? wakePacket.count : 0
        let frame = captured.dropFirst(echoLength)
        if frame.isEmpty || frame.elementsEqual(wakePacket) { return .wakeEchoOnly }
        guard frame.count >= 3, let length = frame.dropFirst().first, Int(length) == frame.count else {
            return .incompleteFrame
        }
        guard frame.reduce(0, &+) == 0 else { return .invalidChecksum }
        return .framedResponse
    }

    public enum StandardReply: Equatable, Sendable {
        case validResponse
        case noData
        case initializationFailed
        case unrecognized
        case canResponse(responders: [String])
        case protocolUnconfirmed
    }

    /// Interpret the protocol reported after the standard vehicle read.
    public static func confirmsForcedFastInit(_ reply: String) -> Bool {
        let rows = compactRows(reply).filter { $0 != "ATDPN" }
        return rows == ["5"]
    }

    /// CAN responses and contradictory protocol reports are kept distinct from K-line evidence.
    public static func assessStandardProbe(reply: String, protocolAfterRead: String) -> StandardReply {
        let canResponders = HondaModuleProbe.functionalControlResponders(reply: reply)
        if !canResponders.isEmpty { return .canResponse(responders: canResponders) }
        guard confirmsForcedFastInit(protocolAfterRead) else { return .protocolUnconfirmed }
        return classifyStandardReply(reply)
    }

    /// Checks a header-on ISO 14230-4 reply to SAE mode 01 PID 00.
    public static func classifyStandardReply(_ reply: String) -> StandardReply {
        let rows = compactRows(reply).compactMap { row -> String? in
            if row == "0100" || row == "SEARCHING..." { return nil }
            let success = "BUSINIT:...OK"
            let cleaned = row.hasPrefix(success) ? String(row.dropFirst(success.count)) : row
            return cleaned.isEmpty ? nil : cleaned
        }
        if rows == ["NODATA"] { return .noData }
        if rows.count == 1,
           rows[0] == "UNABLETOCONNECT" || (rows[0].hasPrefix("BUSINIT:") && rows[0].hasSuffix("ERROR")) {
            return .initializationFailed
        }
        if rows == ["BUSINIT:", "ERROR"] || rows == ["BUSINIT:...", "ERROR"] {
            return .initializationFailed
        }
        if !rows.isEmpty, rows.allSatisfy(isSupportedPIDResponse) { return .validResponse }
        return .unrecognized
    }

    private static func compactRows(_ reply: String) -> [String] {
        let trimmed = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        let body = trimmed.last == ">" ? trimmed.dropLast() : trimmed[...]
        return body.split(whereSeparator: \.isNewline)
            .map { $0.filter { !$0.isWhitespace }.uppercased() }
            .filter { !$0.isEmpty }
    }

    private static func isSupportedPIDResponse(_ row: String) -> Bool {
        // A six-byte payload, with either an inline length or a separate length byte.
        guard row.count == 20 || row.count == 22,
              let bytes = decodeHexBytes(row[...]) else { return false }
        let payloadStart = bytes.count - 7
        guard bytes[0] & 0xC0 == 0x80, bytes[1] == 0xF1,
              bytes[payloadStart] == 0x41, bytes[payloadStart + 1] == 0x00 else { return false }
        let length = bytes[0] & 0x3F
        if payloadStart == 3 {
            guard length == 6 else { return false }
        } else {
            guard length == 0, bytes[3] == 6 else { return false }
        }
        return bytes.dropLast().reduce(0, &+) == bytes[bytes.count - 1]
    }

    private static func decodeHexBytes(_ hex: Substring) -> [UInt8]? {
        var bytes: [UInt8] = []
        var remaining = hex
        while !remaining.isEmpty {
            let pair = remaining.prefix(2)
            guard pair.utf8.count == 2,
                  pair.utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }),
                  let byte = UInt8(pair, radix: 16) else { return nil }
            bytes.append(byte)
            remaining = remaining.dropFirst(2)
        }
        return bytes
    }
}

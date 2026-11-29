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
        guard row.count == 20 || row.count == 22 else { return false }
        var bytes: [UInt8] = []
        var remaining = row[...]
        while !remaining.isEmpty {
            let pair = remaining.prefix(2)
            guard pair.utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) }),
                  let byte = UInt8(pair, radix: 16) else { return false }
            bytes.append(byte)
            remaining = remaining.dropFirst(2)
        }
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
}

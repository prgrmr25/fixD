import Foundation

/// Reads the adapter's headers-off, CAN auto-formatted ISO-TP presentation.
public enum ELMFormattedCANReply {
    /// Extracts one complete Honda PCM 2662 body. The caller must establish the
    /// directed request and exact receive filter because this reply omits the CAN ID.
    public static func hondaKnockBody(reply: String) -> [UInt8]? {
        let bytes = reply.utf8
        guard bytes.count <= 16_385, bytes.allSatisfy({
            (0x20...0x7E).contains($0) || $0 == 0x09 || $0 == 0x0A || $0 == 0x0D
        }) else { return nil }

        let trimmed = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        let text = trimmed.last == ">" ? trimmed.dropLast() : trimmed[...]
        let lines = text.split(whereSeparator: \.isNewline)
            .map { $0.filter { !$0.isWhitespace } }
            .filter { !$0.isEmpty }
        let segmentLengths = [6, 7, 7, 7, 7, 7, 7, 7, 2]
        guard lines.count == segmentLengths.count + 1, lines.first == "039" else { return nil }

        var payload: [UInt8] = []
        payload.reserveCapacity(57)
        for (index, line) in lines.dropFirst().enumerated() {
            let length = segmentLengths[index]
            guard line.hasPrefix("\(index):"), line.utf8.count == 2 + length * 2 else { return nil }
            var digits = line.dropFirst(2).makeIterator()
            for _ in 0..<length {
                guard let high = digits.next()?.hexDigitValue, let low = digits.next()?.hexDigitValue else {
                    return nil
                }
                payload.append(UInt8(high * 16 + low))
            }
        }

        guard payload.starts(with: [0x62, 0x26, 0x62]) else { return nil }
        return Array(payload.dropFirst(3))
    }
}

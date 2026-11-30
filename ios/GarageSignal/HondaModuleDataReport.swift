import DiagnosticsCore
import Foundation

/// Labels service-data bytes using Honda family references for the shareable scan report.
enum HondaModuleDataReport {
    private struct Field {
        let name: String
        let offset: Int
        let count: Int
        let mask: UInt8?

        init(_ name: String, _ offset: Int, count: Int = 1, mask: UInt8? = nil) {
            self.name = name
            self.offset = offset
            self.count = count
            self.mask = mask
        }
    }

    static func note(for read: HondaModuleRead, reply: String) -> String? {
        guard let body = ELMResponseParser.hondaReadBodyPrefix(reply: reply, for: read),
              !body.isEmpty else { return nil }
        let fields: [Field]
        switch read {
        case .pcmKnock:
            fields = knockFields
        case .pcmKnockCircuit:
            fields = [
                .init("Bank 1 knock sensor circuit voltage", 44),
                .init("Bank 2 knock sensor circuit voltage", 45)
            ]
        case .pcmCylinderKnockRetard:
            fields = [
                .init("Cylinder 1 retard", 7), .init("Cylinder 2 retard", 8),
                .init("Cylinder 3 retard", 9), .init("Cylinder 4 retard", 10),
                .init("Long-term knock retard", 21)
            ]
        case .transmissionSolenoids:
            fields = [
                .init("Shift solenoid C", 5, mask: 0x20),
                .init("Lockup solenoid", 7, mask: 0x40),
                .init("Clutch pressure control D current command", 17),
                .init("Clutch pressure control D actual current", 18)
            ]
        case .transmissionSwitches:
            fields = [
                .init("Selector P", 5, mask: 0x80), .init("Selector R", 5, mask: 0x40),
                .init("Selector N", 5, mask: 0x20), .init("Selector D", 5, mask: 0x10),
                .init("Selector S", 5, mask: 0x08),
                .init("2nd clutch pressure switch", 19, mask: 0x80),
                .init("3rd clutch pressure switch", 19, mask: 0x40),
                .init("4th clutch pressure switch", 19, mask: 0x20),
                .init("5th clutch pressure switch", 19, mask: 0x10),
                .init("6th clutch pressure switch", 19, mask: 0x08),
                .init("Lockup solenoid switch", 21, mask: 0x01)
            ]
        case .transmissionLockupData:
            fields = [
                .init("Lockup solenoid current command", 22, count: 2),
                .init("Lockup solenoid actual current", 24, count: 2)
            ]
        default:
            return nil
        }
        let id = String(format: "%04X", Int(read.rawValue))
        return describe(id, body: body, expected: read.expectedBodyLength, fields: fields)
    }

    static func transmissionDataNote(reply: String) -> String? {
        guard let response = try? ELMResponseParser.parse(reply, for: .hondaTransmissionData).first,
              case .manufacturerData(let body) = response.outcome, body.count == 36 else { return nil }
        let fields: [Field] = [
            .init("Vehicle speed", 4), .init("Engine RPM", 7, count: 2),
            .init("Output shaft RPM", 9, count: 2), .init("Input shaft RPM", 11, count: 2),
            .init("ATF temperature", 26), .init("Battery voltage", 27),
            .init("Shift control", 28), .init("Target gear", 29, mask: 0x0F)
        ]
        return describe("2201", body: body, expected: 36, fields: fields)
    }

    static func groupedKnockNote(body: [UInt8]) -> String {
        describe("2662 from grouped read", body: body, expected: HondaModuleRead.pcmKnock.expectedBodyLength, fields: knockFields)
    }

    private static let knockFields: [Field] = [
        .init("Knock advance", 7), .init("Knock retard", 8),
        .init("Knock sensor input voltage", 9), .init("Knock control factor", 10),
        .init("EGR-related knock control factor", 11),
        .init("Knock sensor circuit diagnostic voltage", 37),
        .init("High-resolution camshaft advance command", 52, count: 2)
    ]

    private static func describe(_ id: String, body: [UInt8], expected: Int, fields: [Field]) -> String {
        var lines = [
            "\(id) · \(body.count) of \(expected) data bytes",
            "Offsets are zero-based from the start of the data body. Hex bytes by offset"
        ]
        for start in stride(from: 0, to: body.count, by: 8) {
            let end = min(start + 8, body.count)
            let bytes = body[start..<end].map(hex).joined(separator: " ")
            lines.append(String(format: "  %02d  %@", start, bytes))
        }
        lines.append("Honda family reference fields · raw values")
        for field in fields {
            let end = field.offset + field.count
            let range = field.count == 1 ? "\(field.offset)" : "\(field.offset)–\(end - 1)"
            let mask = field.mask.map { " mask \(hex($0))" } ?? ""
            let value: String
            if end > body.count {
                value = "Not received"
            } else if let fieldMask = field.mask {
                value = hex(body[field.offset] & fieldMask)
            } else {
                value = body[field.offset..<end].map(hex).joined(separator: " ")
            }
            lines.append("  [\(range)\(mask)] \(field.name) — \(value)")
        }
        return lines.joined(separator: "\n")
    }

    private static func hex(_ byte: UInt8) -> String {
        String(format: "%02X", Int(byte))
    }
}

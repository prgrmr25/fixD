/// Fixed adapter command variants for recovering one directed PCM diagnostic reply.
public enum PCMReplyRecoveryRead: CaseIterable, Equatable, Sendable {
    case rawIdentification
    case rawKnock

    public var request: DiagnosticRequest {
        switch self {
        case .rawIdentification: return .hondaModuleRead(.pcmIdentification)
        case .rawKnock: return .hondaModuleRead(.pcmKnock)
        }
    }

    /// The leading byte is the ISO-TP payload length. Padding fills the eight-byte CAN data field.
    public var command: String {
        switch self {
        case .rawIdentification: return "0322260000000000"
        case .rawKnock: return "0322266200000000"
        }
    }

    public var bytes: [UInt8] {
        Array((command + "\r").utf8)
    }

    /// Removes only whole echo rows for the alternate command before strict parsing.
    public func replyForParsing(_ reply: String) -> String {
        var result = ""
        var lineStart = reply.startIndex
        for lineEnd in reply.indices where reply[lineEnd].isNewline {
            if !isEcho(reply[lineStart..<lineEnd]) {
                result.append(contentsOf: reply[lineStart...lineEnd])
            }
            lineStart = reply.index(after: lineEnd)
        }
        let lastLine = reply[lineStart...]
        if !isEcho(lastLine) {
            result.append(contentsOf: lastLine)
        }
        return result
    }

    private func isEcho(_ line: Substring) -> Bool {
        line.filter { $0 != " " && $0 != "\t" }.elementsEqual(command)
    }
}

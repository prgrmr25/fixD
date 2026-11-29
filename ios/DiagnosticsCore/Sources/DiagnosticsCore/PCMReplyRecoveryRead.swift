/// Fixed adapter command variants for recovering one directed PCM diagnostic reply.
public enum PCMReplyRecoveryRead: CaseIterable, Equatable, Sendable {
    case countedKnock
    case rawIdentification
    case rawKnock

    public var request: DiagnosticRequest {
        switch self {
        case .countedKnock, .rawKnock: return .hondaModuleRead(.pcmKnock)
        case .rawIdentification: return .hondaModuleRead(.pcmIdentification)
        }
    }

    public var command: String {
        switch self {
        // The trailing digit is the adapter's response limit, not a CAN payload byte.
        case .countedKnock: return "2226629"
        // In CAF0 the leading byte is the ISO-TP single-frame payload length.
        case .rawIdentification: return "03222600"
        case .rawKnock: return "03222662"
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

/// Summarizes observed BLE reply fragments without interpreting or assembling a diagnostic response.
public struct AdapterReplyCapture: Sendable {
    private static let maximumNotificationSizes = 32
    private static let maximumUnpromptedBytes = 512
    private static let maximumTrailingBytes = 96

    /// Sizes of the first 32 nonempty notifications.
    public private(set) var notificationSizes: [Int] = []
    public private(set) var notificationCount = 0
    public private(set) var totalBytes = 0
    /// Zero-based byte offset of the first adapter prompt in the capture.
    public private(set) var promptOffset: Int?
    /// First 512 received bytes while the capture has no prompt.
    public private(set) var unpromptedBytes: [UInt8] = []
    public private(set) var trailingByteCount = 0
    /// First 96 bytes observed after the first prompt, in callback order.
    public private(set) var trailingBytes: [UInt8] = []

    public init() {}

    public mutating func record(_ bytes: [UInt8]) {
        guard !bytes.isEmpty else { return }

        notificationCount += 1
        if notificationSizes.count < Self.maximumNotificationSizes {
            notificationSizes.append(bytes.count)
        }
        let notificationOffset = totalBytes
        totalBytes += bytes.count

        let trailingStart: Int
        if promptOffset != nil {
            trailingStart = bytes.startIndex
        } else {
            guard let prompt = bytes.firstIndex(of: 0x3E) else {
                unpromptedBytes.append(contentsOf: bytes.prefix(Self.maximumUnpromptedBytes - unpromptedBytes.count))
                return
            }
            unpromptedBytes.removeAll()
            promptOffset = notificationOffset + prompt
            trailingStart = bytes.index(after: prompt)
        }

        let trailing = bytes[trailingStart...]
        trailingByteCount += trailing.count
        trailingBytes.append(contentsOf: trailing.prefix(Self.maximumTrailingBytes - trailingBytes.count))
    }
}

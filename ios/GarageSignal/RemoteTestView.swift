import Foundation
import Security
import SwiftUI

enum RemoteDiagnosticTest: String, Codable {
    case snapshot
    case pcm
    case transmission
    case misfire

    fileprivate var title: String {
        switch self {
        case .snapshot: return "Vehicle snapshot"
        case .pcm: return "PCM read"
        case .transmission: return "Transmission read"
        case .misfire: return "Misfire monitor"
        }
    }
}

struct RemoteDiagnosticResult: Codable {
    let outcome: String
    let report: String?
}

@MainActor
struct RemoteTestView: View {
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject var bridge: BluetoothBridge
    @ObservedObject var testSession: RemoteTestSession
    @State private var serverURL = ""
    @State private var phoneToken = ""

    var body: some View {
        GarageScreen {
            GaragePanel {
                VStack(alignment: .leading, spacing: 14) {
                    Text("Run read-only diagnostics and send the results to your test server.")
                        .font(.subheadline)
                        .foregroundStyle(GarageTheme.mutedText)
                    Text("Connect FIXD and park before testing. Remote tests can run while Garage Signal is in the foreground. Your session stays signed in when you switch apps.")
                        .font(.subheadline)
                        .foregroundStyle(GarageTheme.mutedText)

                    VStack(alignment: .leading, spacing: 6) {
                        Text("Server URL")
                            .font(.subheadline.weight(.semibold))
                        if let connectedServer = testSession.connectedServer {
                            Text(connectedServer)
                                .font(.subheadline)
                                .textSelection(.enabled)
                        } else {
                            TextField("https://", text: $serverURL)
                                .keyboardType(.URL)
                                .textContentType(.URL)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .textFieldStyle(.roundedBorder)
                                .accessibilityLabel("Server URL")
                        }
                    }

                    if !testSession.isRunning {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Phone token")
                                .font(.subheadline.weight(.semibold))
                            SecureField("Paste the session token", text: $phoneToken)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .textFieldStyle(.roundedBorder)
                                .accessibilityLabel("Phone token")
                        }
                    }

                    if testSession.isRunning {
                        Button("Stop Remote Tests", role: .destructive) {
                            testSession.stop()
                        }
                        .buttonStyle(.bordered)
                    } else {
                        Button("Start Remote Tests") {
                            guard scenePhase == .active else { return }
                            if testSession.start(serverURL: serverURL, phoneToken: phoneToken, bridge: bridge) {
                                phoneToken.removeAll()
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(scenePhase != .active || !bridge.canStartLiveScan ||
                                  serverURL.isEmpty || phoneToken.isEmpty)
                    }
                }
            }

            GaragePanel {
                VStack(alignment: .leading, spacing: 6) {
                    Label(
                        bridge.canStartLiveScan ? "FIXD ready" : "FIXD busy or disconnected",
                        systemImage: bridge.canStartLiveScan ? "checkmark.circle" : "exclamationmark.circle"
                    )
                    .font(.subheadline.weight(.semibold))
                    Text(testSession.status)
                        .font(.subheadline)
                        .foregroundStyle(GarageTheme.mutedText)
                }
                .accessibilityElement(children: .combine)
            }
        }
        .navigationTitle("Remote Tests")
    }
}

private struct RemoteTestCredentials: Codable {
    let serverURL: String
    let phoneToken: String
    var expiresAt: Date

    private static var keychainQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "com.ayub.garagesignalobd.remote-test",
            kSecAttrAccount as String: "active-session",
        ]
    }

    static func load() -> Self? {
        var query = keychainQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var value: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &value) == errSecSuccess,
              let data = value as? Data else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }

    func save() -> Bool {
        guard let data = try? JSONEncoder().encode(self) else { return false }
        let attributes = [kSecValueData as String: data]
        let update = SecItemUpdate(Self.keychainQuery as CFDictionary, attributes as CFDictionary)
        if update == errSecSuccess { return true }
        guard update == errSecItemNotFound else { return false }
        var item = Self.keychainQuery
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }

    static func clear() {
        SecItemDelete(keychainQuery as CFDictionary)
    }
}

@MainActor
final class RemoteTestSession: ObservableObject {
    @Published private(set) var status = "Session off"
    @Published private(set) var isRunning = false
    @Published private(set) var connectedServer: String?
    private var sessionID: UUID?
    private var worker: Task<Void, Never>?
    private var activeRelay: RemoteTestRelay?
    private var credentials: RemoteTestCredentials?
    private var isForeground = false
    private var foregroundEpoch = 0
    private var foregroundWaiter: CheckedContinuation<Void, Never>?

    func sceneChanged(isActive: Bool, bridge: BluetoothBridge) {
        if isForeground != isActive {
            isForeground = isActive
            foregroundEpoch += 1
        }
        guard isActive else {
            if isRunning { status = "Remote tests paused until you return to Garage Signal." }
            return
        }

        if let credentials {
            guard credentials.expiresAt > .now else {
                finish("Session expired. Start a new session to resume.")
                return
            }
            resumeForegroundWaiter()
        } else if let saved = RemoteTestCredentials.load() {
            guard saved.expiresAt > .now,
                  let relay = RemoteTestRelay(serverURL: saved.serverURL, phoneToken: saved.phoneToken) else {
                finish("Session expired. Start a new session to resume.")
                return
            }
            begin(relay: relay, credentials: saved, bridge: bridge)
        }
    }

    func start(serverURL: String, phoneToken: String, bridge: BluetoothBridge) -> Bool {
        guard isForeground, !isRunning, bridge.canStartLiveScan else { return false }
        let saved = RemoteTestCredentials(
            serverURL: serverURL.trimmingCharacters(in: .whitespacesAndNewlines),
            phoneToken: phoneToken.trimmingCharacters(in: .whitespacesAndNewlines),
            expiresAt: .now.addingTimeInterval(45 * 60)
        )
        guard let relay = RemoteTestRelay(serverURL: saved.serverURL, phoneToken: saved.phoneToken) else {
            status = "Enter an HTTPS server URL and a valid phone token."
            return false
        }
        guard saved.save() else {
            relay.close()
            status = "This iPhone couldn’t save the remote session."
            return false
        }
        begin(relay: relay, credentials: saved, bridge: bridge)
        return true
    }

    func stop() {
        guard isRunning else { return }
        finish("Session stopped", revoke: true)
    }

    private func begin(relay: RemoteTestRelay, credentials: RemoteTestCredentials, bridge: BluetoothBridge) {
        let id = UUID()
        sessionID = id
        activeRelay = relay
        self.credentials = credentials
        connectedServer = credentials.serverURL
        isRunning = true
        status = "Connecting to test server..."
        worker = Task { [weak self] in
            guard let self else { return }
            await self.run(relay: relay, bridge: bridge, sessionID: id)
        }
    }

    private func finish(_ message: String, revoke: Bool = false) {
        let relay = activeRelay
        sessionID = nil
        worker?.cancel()
        worker = nil
        activeRelay = nil
        credentials = nil
        connectedServer = nil
        isRunning = false
        status = message
        RemoteTestCredentials.clear()
        resumeForegroundWaiter()
        if revoke, let relay {
            Task { await relay.revoke() }
        }
    }

    private func resumeForegroundWaiter() {
        let waiter = foregroundWaiter
        foregroundWaiter = nil
        waiter?.resume()
    }

    private func updateExpiry(_ expiresAt: Date?) {
        guard let expiresAt, var credentials, expiresAt < credentials.expiresAt else { return }
        credentials.expiresAt = expiresAt
        self.credentials = credentials
        _ = credentials.save()
    }

    private func run(relay: RemoteTestRelay, bridge: BluetoothBridge, sessionID id: UUID) async {
        defer { relay.close() }
        var attemptedJobs: Set<String> = []
        var pendingResult: RemoteTestRelay.ResultRequest?
        var failedDeliveries = 0

        while sessionID == id && !Task.isCancelled {
            if !isForeground {
                await withCheckedContinuation { foregroundWaiter = $0 }
                continue
            }
            guard let expiresAt = credentials?.expiresAt, expiresAt > .now else {
                finish("Session expired. Start a new session to resume.")
                return
            }

            do {
                if let result = pendingResult {
                    try await relay.send(result)
                    try Task.checkCancellation()
                    pendingResult = nil
                    failedDeliveries = 0
                    if isForeground { status = "Result sent. Waiting for a test." }
                } else {
                    let ready = bridge.canStartLiveScan
                    let epoch = foregroundEpoch
                    let response = try await relay.poll(ready: ready)
                    try Task.checkCancellation()
                    updateExpiry(response.expiresAt)
                    if let job = response.job {
                        guard ready, attemptedJobs.insert(job.id).inserted else {
                            throw RemoteTestRelay.Failure.invalidResponse
                        }
                        guard isForeground, epoch == foregroundEpoch else {
                            pendingResult = .init(id: job.id, outcome: "cancelled", report: nil)
                            continue
                        }
                        status = "Running \(job.test.title)..."
                        let result = await bridge.runRemoteTest(job.test)
                        try Task.checkCancellation()
                        pendingResult = .init(id: job.id, outcome: result.outcome, report: result.report)
                        continue
                    }
                    if isForeground { status = ready ? "Waiting for a test." : "Waiting for FIXD." }
                }
                try await Task.sleep(for: .seconds(2))
            } catch is CancellationError {
                return
            } catch RemoteTestRelay.Failure.expired {
                if sessionID == id { finish(RemoteTestRelay.Failure.expired.message) }
                return
            } catch RemoteTestRelay.Failure.rejectedResult {
                pendingResult = nil
                failedDeliveries = 0
                if isForeground { status = "The server stopped accepting that result. Waiting for a test." }
            } catch {
                guard sessionID == id, !Task.isCancelled else { return }
                if !isForeground { continue }
                if pendingResult != nil {
                    failedDeliveries += 1
                    if failedDeliveries >= 3 {
                        pendingResult = nil
                        failedDeliveries = 0
                        status = "Result delivery failed. The session is still signed in."
                    }
                } else {
                    status = "Connection interrupted. Retrying..."
                }
                do {
                    try await Task.sleep(for: .seconds(4))
                } catch {
                    return
                }
            }
        }
    }
}

private struct RemoteTestRelay {
    enum Failure: Error, Equatable {
        case expired
        case invalidResponse
        case rejectedResult
        case temporary

        var message: String {
            switch self {
            case .expired: return "Session expired or access was revoked."
            case .invalidResponse: return "The test server returned an unexpected response."
            case .rejectedResult: return "The server stopped accepting that result."
            case .temporary: return "The test server is temporarily unavailable."
            }
        }
    }

    struct Job: Decodable {
        let id: String
        let test: RemoteDiagnosticTest
    }

    private struct StopRequest: Encodable {}

    private struct PollRequest: Encodable {
        let ready: Bool
    }

    struct PollResponse: Decodable {
        let job: Job?
        private let expiry: String?

        var expiresAt: Date? {
            guard let expiry else { return nil }
            return (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(expiry))
                ?? (try? Date.ISO8601FormatStyle().parse(expiry))
        }

        private enum CodingKeys: String, CodingKey {
            case job
            case expiry = "expiresAt"
        }
    }

    struct ResultRequest: Encodable {
        let id: String
        let outcome: String
        let report: String?
    }

    private final class RejectRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping @Sendable (URLRequest?) -> Void
        ) {
            completionHandler(nil)
        }
    }

    private let pollURL: URL
    private let resultURL: URL
    private let stopURL: URL
    private let token: String
    private let session: URLSession

    init?(serverURL: String, phoneToken: String) {
        let trimmedURL = serverURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedToken = phoneToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var origin = URLComponents(string: trimmedURL), origin.scheme?.lowercased() == "https",
              let host = origin.host, !host.isEmpty,
              origin.user == nil, origin.password == nil, origin.query == nil, origin.fragment == nil,
              ["", "/"].contains(origin.percentEncodedPath),
              Self.isToken(trimmedToken) else { return nil }
        origin.path = "/v1/poll"
        guard let pollURL = origin.url else { return nil }
        origin.path = "/v1/result"
        guard let resultURL = origin.url else { return nil }
        origin.path = "/v1/stop"
        guard let stopURL = origin.url else { return nil }
        self.pollURL = pollURL
        self.resultURL = resultURL
        self.stopURL = stopURL
        token = trimmedToken
        session = Self.makeSession()
    }

    private static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 8
        configuration.timeoutIntervalForResource = 12
        return URLSession(configuration: configuration, delegate: RejectRedirects(), delegateQueue: nil)
    }

    private static func isToken(_ candidate: String) -> Bool {
        candidate.utf8.count == 43 && candidate.utf8.allSatisfy { byte in
            (65...90).contains(byte) || (97...122).contains(byte) || (48...57).contains(byte) ||
            byte == 45 || byte == 95
        }
    }

    func poll(ready: Bool) async throws -> PollResponse {
        let data = try await post(PollRequest(ready: ready), url: pollURL, using: session)
        guard data.count <= 8_192,
              let response = try? JSONDecoder().decode(PollResponse.self, from: data),
              response.job.map({ UUID(uuidString: $0.id)?.uuidString.lowercased() == $0.id }) ?? true else {
            throw Failure.invalidResponse
        }
        return response
    }

    func send(_ result: ResultRequest) async throws {
        _ = try await post(result, url: resultURL, using: session, acceptingResult: true)
    }

    func revoke() async {
        // Use a new session because the polling task cancels its own connection.
        let revocation = Self.makeSession()
        defer { revocation.invalidateAndCancel() }
        _ = try? await post(StopRequest(), url: stopURL, using: revocation)
    }

    func close() {
        session.invalidateAndCancel()
    }

    private func post<Request: Encodable>(
        _ body: Request,
        url: URL,
        using connection: URLSession,
        acceptingResult: Bool = false
    ) async throws -> Data {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONEncoder().encode(body)
        let (data, response) = try await connection.data(for: request)
        guard let http = response as? HTTPURLResponse, http.url == url else {
            throw Failure.invalidResponse
        }
        switch http.statusCode {
        case 200...299: return data
        case 401, 403, 410: throw Failure.expired
        case 409 where acceptingResult: throw Failure.rejectedResult
        case 408, 425, 429, 500...599: throw Failure.temporary
        default: throw Failure.invalidResponse
        }
    }
}

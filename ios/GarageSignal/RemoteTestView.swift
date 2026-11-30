import Foundation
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
    @StateObject private var testSession = RemoteTestSession()
    @State private var serverURL = ""
    @State private var phoneToken = ""

    var body: some View {
        GarageScreen {
            GaragePanel {
                VStack(alignment: .leading, spacing: 14) {
                    Text("Run read-only diagnostics and send the results to your test server.")
                        .font(.subheadline)
                        .foregroundStyle(GarageTheme.mutedText)
                    Text("Connect FIXD and park before testing. Leaving this screen ends the remote session. A test already started can finish on this iPhone.")
                        .font(.subheadline)
                        .foregroundStyle(GarageTheme.mutedText)

                    VStack(alignment: .leading, spacing: 6) {
                        Text("Server URL")
                            .font(.subheadline.weight(.semibold))
                        TextField("https://", text: $serverURL)
                            .keyboardType(.URL)
                            .textContentType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .textFieldStyle(.roundedBorder)
                            .accessibilityLabel("Server URL")
                    }
                    .disabled(testSession.isRunning)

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
        .onDisappear {
            stopTesting()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { stopTesting() }
        }
    }

    private func stopTesting() {
        phoneToken.removeAll()
        testSession.stop()
    }
}

@MainActor
private final class RemoteTestSession: ObservableObject {
    @Published private(set) var status = "Session off"
    @Published private(set) var isRunning = false
    private var sessionID: UUID?
    private var worker: Task<Void, Never>?
    private var activeRelay: RemoteTestRelay?

    func start(serverURL: String, phoneToken: String, bridge: BluetoothBridge) -> Bool {
        guard !isRunning, bridge.canStartLiveScan else { return false }
        guard let relay = RemoteTestRelay(serverURL: serverURL, phoneToken: phoneToken) else {
            status = "Enter an HTTPS server URL and a valid phone token."
            return false
        }
        let id = UUID()
        sessionID = id
        activeRelay = relay
        isRunning = true
        status = "Connecting to test server..."
        worker = Task { [weak self] in
            guard let self else { return }
            await self.run(relay: relay, bridge: bridge, sessionID: id)
        }
        return true
    }

    func stop() {
        guard isRunning else { return }
        finish("Session stopped", revoke: true)
    }

    private func finish(_ message: String, revoke: Bool = false) {
        let relay = activeRelay
        sessionID = nil
        worker?.cancel()
        worker = nil
        activeRelay = nil
        isRunning = false
        status = message
        if revoke, let relay {
            Task { await relay.revoke() }
        }
    }

    private func run(relay: RemoteTestRelay, bridge: BluetoothBridge, sessionID id: UUID) async {
        defer { relay.close() }
        var attemptedJobs: Set<String> = []
        var pendingResult: RemoteTestRelay.ResultRequest?
        var failedDeliveries = 0
        while sessionID == id && !Task.isCancelled {
            do {
                if let result = pendingResult {
                    try await relay.send(result)
                    try Task.checkCancellation()
                    pendingResult = nil
                    failedDeliveries = 0
                    status = "Result sent. Waiting for a test."
                } else {
                    let ready = bridge.canStartLiveScan
                    let job = try await relay.poll(ready: ready)
                    try Task.checkCancellation()
                    if let job {
                        guard ready, attemptedJobs.insert(job.id).inserted else {
                            throw RemoteTestRelay.Failure.invalidResponse
                        }
                        status = "Running \(job.test.title)..."
                        let result = await bridge.runRemoteTest(job.test)
                        try Task.checkCancellation()
                        pendingResult = .init(id: job.id, outcome: result.outcome, report: result.report)
                        continue
                    }
                    status = ready ? "Waiting for a test." : "Waiting for FIXD."
                }
                try await Task.sleep(for: .seconds(2))
            } catch is CancellationError {
                return
            } catch let error as RemoteTestRelay.Failure where error != .temporary {
                if sessionID == id {
                    finish(error.message, revoke: error == .invalidResponse)
                }
                return
            } catch {
                guard sessionID == id, !Task.isCancelled else { return }
                if pendingResult != nil {
                    failedDeliveries += 1
                    if failedDeliveries >= 3 {
                        finish("Result delivery failed. Start a new session to resume.", revoke: true)
                        return
                    }
                }
                status = "Connection interrupted. Retrying..."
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
        case temporary

        var message: String {
            switch self {
            case .expired: return "Session expired or access was revoked."
            case .invalidResponse: return "The test server returned an unexpected response."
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

    private struct PollResponse: Decodable {
        let job: Job?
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

    func poll(ready: Bool) async throws -> Job? {
        let data = try await post(PollRequest(ready: ready), url: pollURL, using: session)
        guard data.count <= 8_192,
              let response = try? JSONDecoder().decode(PollResponse.self, from: data),
              response.job.map({ UUID(uuidString: $0.id)?.uuidString.lowercased() == $0.id }) ?? true else {
            throw Failure.invalidResponse
        }
        return response.job
    }

    func send(_ result: ResultRequest) async throws {
        _ = try await post(result, url: resultURL, using: session)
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

    private func post<Request: Encodable>(_ body: Request, url: URL, using connection: URLSession) async throws -> Data {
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
        case 408, 425, 429, 500...599: throw Failure.temporary
        default: throw Failure.invalidResponse
        }
    }
}

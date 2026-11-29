import DiagnosticsCore
import SwiftUI

private struct VehicleModule: Identifiable {
    let id: String
    let name: String
    let icon: String
    let detail: String
    let readings: [String]
    let serviceFunctions: [String]
    var probe: HondaModuleProbe? = nil

    static let powertrain: [VehicleModule] = [
        .init(
            id: "pcm", name: "Engine and PCM", icon: "engine.combustion",
            detail: "3.7 L V6 · PGM-FI powertrain control",
            readings: [
                "Factory PCM identification and calibration",
                "Manufacturer-specific DTCs",
                "Freeze frame and monitor readiness"
            ],
            serviceFunctions: ["PCM learned-value reset", "Throttle position learn", "Idle learn"],
            probe: .powertrain
        ),
        .init(
            id: "transmission", name: "Automatic transmission", icon: "gearshape.2",
            detail: "Six-speed automatic · torque converter and lock-up clutch",
            readings: [
                "Current and commanded gear",
                "Torque converter clutch state", "Torque converter slip",
                "Transmission diagnostics and calibration identification"
            ],
            serviceFunctions: ["Transmission adaptation or relearn, where supported"],
            probe: .transmission
        ),
        .init(
            id: "shawd", name: "SH-AWD", icon: "car.side",
            detail: "Super Handling All-Wheel Drive · rear differential and torque distribution",
            readings: [
                "SH-AWD DTCs", "Rear differential temperature, if exposed",
                "Left and right rear clutch command or current, if exposed",
                "Torque distribution data, if exposed"
            ],
            serviceFunctions: ["OEM SH-AWD function tests, where supported"],
            probe: .shawd
        ),
    ]

    static let otherSystems: [VehicleModule] = [
        .init(
            id: "vsa", name: "ABS and VSA", icon: "steeringwheel",
            detail: "Braking and vehicle stability",
            readings: ["Chassis DTCs", "Four wheel speeds", "Steering angle and yaw data, if exposed"],
            serviceFunctions: ["VSA sensor calibration, where supported"],
            probe: .absVSA
        ),
        .init(
            id: "srs", name: "SRS", icon: "person.crop.circle",
            detail: "Airbag and supplemental restraint diagnostics",
            readings: ["SRS DTCs", "Control unit identification, if exposed"],
            serviceFunctions: [],
            probe: .srs
        ),
        .init(
            id: "tpms", name: "TPMS", icon: "exclamationmark.circle",
            detail: "Tire pressure monitoring",
            readings: ["TPMS DTCs", "Per-wheel pressure and sensor state, if exposed"],
            serviceFunctions: ["Sensor registration, where supported"],
            probe: .tpms
        ),
        .init(
            id: "body", name: "Body and multiplex", icon: "car.rear",
            detail: "Body control, cluster and trim-dependent modules",
            readings: [
                "Body DTCs", "Battery voltage and body switch states, if exposed",
                "Instrument cluster identification, if exposed", "Parking assistance status, if equipped"
            ],
            serviceFunctions: [],
            probe: .instrumentCluster
        ),
        .init(
            id: "climate", name: "Climate control", icon: "thermometer.medium",
            detail: "HVAC diagnostics, where the module is accessible",
            readings: ["Climate DTCs", "Temperature sensors and actuator position, if exposed"],
            serviceFunctions: []
        ),
    ]
}

struct ModuleCatalogView: View {
    @ObservedObject var vehicle: VehicleTelemetry
    @ObservedObject var bridge: BluetoothBridge
    let onOpenAdapter: () -> Void

    var body: some View {
        GarageScreen {
            Text("2011 Acura MDX 3.7L SH-AWD")
                .font(.title2.bold())
            VehicleLinkPanel(vehicle: vehicle)
            section("Powertrain", modules: VehicleModule.powertrain)
            section("Other systems", modules: VehicleModule.otherSystems)
        }
        .navigationTitle("Vehicle modules")
    }

    private func section(_ title: String, modules: [VehicleModule]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.headline)
            GaragePanel {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(modules) { module in
                        if module.id != modules.first?.id {
                            Divider()
                        }
                        NavigationLink {
                            ModuleDetailsView(
                                module: module,
                                vehicle: vehicle,
                                bridge: bridge,
                                onOpenAdapter: onOpenAdapter
                            )
                        } label: {
                            Label {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(module.name)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary)
                                    Text(module.detail)
                                        .font(.caption)
                                        .foregroundStyle(GarageTheme.mutedText)
                                }
                            } icon: {
                                Image(systemName: module.icon)
                                    .foregroundStyle(GarageTheme.accent)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier(module.id)
                    }
                }
            }
        }
    }
}

private struct VehicleLinkPanel: View {
    @ObservedObject var vehicle: VehicleTelemetry

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Vehicle link").font(.headline)
            GaragePanel {
                VStack(alignment: .leading, spacing: 10) {
                    LabeledContent("FIXD adapter", value: vehicle.isAdapterConnected ? "Connected" : "Disconnected")
                    LabeledContent("Standard OBD-II", value: diagnosticStatus)
                    if !vehicle.responders.isEmpty {
                        LabeledContent(vehicle.isAdapterConnected ? "ECU responders" : "Last ECU responders",
                                       value: vehicle.responders.count.formatted())
                    }
                    if let updated = vehicle.lastUpdated {
                        LabeledContent("Last reading", value: updated.formatted(date: .abbreviated, time: .shortened))
                    }
                }
                .font(.subheadline)
            }
        }
    }

    private var diagnosticStatus: String {
        if vehicle.isMonitoring { return "Monitoring" }
        if vehicle.lastUpdated != nil { return "Last readings available" }
        if vehicle.isAdapterConnected { return vehicle.responders.isEmpty ? "Awaiting vehicle response" : "Vehicle responded" }
        return "No vehicle data"
    }
}

private struct SHAWDWakeCaptureValidator: View {
    @State private var rawHex = ""
    @State private var result: HondaSHAWDKLine.WakeCapture?
    @FocusState private var inputFocused: Bool

    var body: some View {
        DisclosureGroup("Validate Honda wake capture") {
            VStack(alignment: .leading, spacing: 10) {
                Text("Paste captured hex bytes to check the frame length and checksum offline. ECU identity requires independent verification.")
                    .font(.caption)
                    .foregroundStyle(GarageTheme.mutedText)

                Text("Wake candidate \(HondaSHAWDKLine.wakePacketHex)")
                    .font(.caption.monospaced())
                    .foregroundStyle(GarageTheme.mutedText)
                    .textSelection(.enabled)

                TextField("Wake capture hex", text: $rawHex, prompt: Text("Paste hex bytes"), axis: .vertical)
                    .textFieldStyle(.roundedBorder)
                    .font(.body.monospaced())
                    .lineLimit(2...4)
                    .keyboardType(.asciiCapable)
                    .autocorrectionDisabled()
                    .focused($inputFocused)
                    .accessibilityIdentifier("shawd-wake-capture-input")
                    .onChange(of: rawHex) { _, _ in result = nil }

                Button("Validate capture", systemImage: "checkmark") {
                    result = HondaSHAWDKLine.assessWakeCapture(rawHex)
                    inputFocused = false
                }
                .buttonStyle(.bordered)
                .disabled(rawHex.allSatisfy { $0.isWhitespace })
                .accessibilityIdentifier("validate-shawd-wake-capture")

                if let result {
                    Text(resultMessage(result))
                        .font(.subheadline.weight(.semibold))
                        .accessibilityIdentifier("shawd-wake-capture-result")
                }
            }
            .padding(.top, 8)
        }
    }

    private func resultMessage(_ result: HondaSHAWDKLine.WakeCapture) -> String {
        switch result {
        case .noCapture:
            return "Enter captured hex bytes."
        case .malformedHex:
            return "Use complete hex bytes with digits 0–9 and letters A–F."
        case .wakeEchoOnly:
            return "Wake echo only."
        case .incompleteFrame:
            return "The capture does not contain exactly one complete frame."
        case .invalidChecksum:
            return "The frame checksum is invalid."
        case .framedResponse:
            return "The frame length and checksum are valid."
        }
    }
}

private struct ModuleDetailsView: View {
    let module: VehicleModule
    @ObservedObject var vehicle: VehicleTelemetry
    @ObservedObject var bridge: BluetoothBridge
    let onOpenAdapter: () -> Void
    @State private var pcmCaptureCondition: FIXDLiveSession.PCMCaptureCondition?
    @State private var pcmOilWarningLamp: FIXDLiveSession.OilWarningLamp = .notRecorded

    private var isEngine: Bool { module.id == "pcm" }

    private var unverifiedModuleDetail: String {
        switch module.probe {
        case .shawd, .absVSA, .tpms, .srs:
            return "Acura documents a diagnostic connection on K-line (DLC pin 7). The scan below checks the CAN route."
        case .instrumentCluster:
            return "Acura checks the cluster through body electrical diagnostics. The scan below checks a direct CAN route."
        case .powertrain:
            return "ECU labels identify standard OBD-II responders. The factory PCM identity is unverified."
        default:
            return "\(module.name) identification and diagnostics require a verified module-specific response."
        }
    }

    var body: some View {
        GarageScreen {
            Text(module.detail)
                .font(.title3.bold())

            VehicleLinkPanel(vehicle: vehicle)

            section("Module status") {
                VStack(alignment: .leading, spacing: 6) {
                    if isEngine {
                        Text(vehicle.responders.isEmpty ? "Awaiting standard OBD-II data" : "Standard OBD-II responses received")
                            .font(.subheadline.weight(.semibold))
                    }
                    if module.probe == .transmission,
                       bridge.moduleProbeResult[.transmission]?.transmission != nil {
                        Text(vehicle.isAdapterConnected ? "Transmission responded" : "Last transmission response")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(GarageTheme.accent)
                        Text("The response matches the Honda automatic transmission family.")
                            .font(.caption)
                            .foregroundStyle(GarageTheme.mutedText)
                    } else {
                        Text("Vehicle support unverified")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(GarageTheme.warning)
                        Text(unverifiedModuleDetail)
                            .font(.caption)
                            .foregroundStyle(GarageTheme.mutedText)
                    }
                }
            }

            if let probe = module.probe {
                moduleScan(probe)
            }

            if module.probe == .shawd {
                shawdKLineCheck
            }

            if isEngine {
                pcmReadings
                engineReadings
                section("Cylinder misfire monitor") {
                    MisfireMonitorView(bridge: bridge, onOpenAdapter: onOpenAdapter)
                }
                engineTroubleCodes
            }

            items(isEngine ? "Additional PCM diagnostics" : "Read-only diagnostics",
                  values: module.readings, status: "Awaiting vehicle validation")
            if !module.serviceFunctions.isEmpty {
                items("Service functions", values: module.serviceFunctions, status: "Unavailable")
            }
        }
        .navigationTitle(module.name)
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: vehicle.isAdapterConnected) { _, isConnected in
            if !isConnected {
                pcmCaptureCondition = nil
                pcmOilWarningLamp = .notRecorded
            }
        }
    }

    private func moduleScan(_ probe: HondaModuleProbe) -> some View {
        let isPCM = probe == .powertrain
        let hasTestReads = isPCM || probe == .transmission
        let scanButtonTitle = hasTestReads ? "Scan module" : "Scan CAN candidate"
        let scanDescription = isPCM
            ? "Scan module reads the oil pressure warning and reference knock values. Share Module Scan includes timing and replies."
            : "Requests a longer adapter receive window for targeted, read-only CAN. The shareable report includes timing and any replies."
        return section("\(probe.title) · read-only scan") {
            VStack(alignment: .leading, spacing: 12) {
                Text(scanDescription)
                    .font(.subheadline)
                    .foregroundStyle(GarageTheme.mutedText)
                Text("Park the vehicle and turn the ignition on before scanning.")
                    .font(.caption)
                    .foregroundStyle(GarageTheme.mutedText)

                if vehicle.isAdapterConnected {
                    Button(scanButtonTitle, systemImage: "magnifyingglass") {
                        bridge.scanModule(probe)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!bridge.canStartModuleProbe)
                    .accessibilityIdentifier("scan-module")

                    if hasTestReads {
                        let details = isPCM
                            ? "Reads PCM data lists 2600, 2660, and 2661."
                            : "Requests raw reference data for solenoids, selector position, pressure switches, and lockup current."
                        VStack(alignment: .leading, spacing: 6) {
                            Button(
                                isPCM ? "Run PCM comparison reads" : "Run transmission data tests",
                                systemImage: "checklist"
                            ) {
                                bridge.testModuleReads(probe)
                            }
                            .buttonStyle(.bordered)
                            .disabled(!bridge.canStartModuleProbe)
                            .accessibilityIdentifier("test-module-reads")

                            Text(details + " Share Module Scan includes the results and any returned frames.")
                                .font(.caption)
                                .foregroundStyle(GarageTheme.mutedText)
                        }
                    }

                    if isPCM {
                        VStack(alignment: .leading, spacing: 6) {
                            Button("Collect extended knock data", systemImage: "waveform.path") {
                                bridge.captureExtendedPCMData()
                            }
                            .buttonStyle(.bordered)
                            .disabled(!bridge.canStartModuleProbe || vehicle.isMonitoring)
                            .accessibilityIdentifier("capture-extended-pcm-data")

                            Text("Requests raw PCM data lists 2662, 2665, and 2694 using read-only CAN commands. If the 2662 reply ends early, the app tries a nine-frame read and may compare raw CAN output when the PCM profile and receive filter match. Share Module Scan includes any raw replies.")
                                .font(.caption)
                                .foregroundStyle(GarageTheme.mutedText)
                        }

                        VStack(alignment: .leading, spacing: 6) {
                            Button("Compare PCM reply formatting", systemImage: "text.alignleft") {
                                bridge.scanModule(.powertrain, comparePCMOutput: true)
                            }
                            .buttonStyle(.bordered)
                            .disabled(!bridge.canStartModuleProbe)
                            .accessibilityIdentifier("compare-pcm-output")

                            Text("Compares compact and spaced replies. If FIXD stops responding, reconnect before scanning again.")
                                .font(.caption)
                                .foregroundStyle(GarageTheme.mutedText)
                        }

                        pcmOilAndKnockCapture
                    }
                } else {
                    Button("Connect to FIXD", systemImage: "antenna.radiowaves.left.and.right", action: onOpenAdapter)
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("connect-module-fixd")
                }

                if let status = bridge.moduleProbeStatus[probe] {
                    Text(status)
                        .font(.subheadline.weight(.medium))
                        .accessibilityIdentifier("module-scan-status")
                }
                if vehicle.isAdapterConnected && !bridge.canStartModuleProbe && vehicle.isMonitoring {
                    Text("Stop live readings before scanning this module.")
                        .font(.caption)
                        .foregroundStyle(GarageTheme.mutedText)
                }

                if probe == .transmission {
                    Divider()
                    TransmissionGaugesView(capture: bridge.moduleProbeResult[probe]?.transmission)
                }

                if let result = bridge.moduleProbeResult[probe] {
                    Divider()
                    VStack(alignment: .leading, spacing: 8) {
                        LabeledContent("Responder", value: result.responder)
                        LabeledContent("Data identifier", value: result.did)
                        LabeledContent("Data bytes", value: result.byteCount.formatted())
                        if let transmission = result.transmission {
                            LabeledContent("Distinction code", value: transmission.distinctionCode)
                            LabeledContent("Data list 2201", value: transmission.dataStatus)
                        }
                        rawResponse("Raw response", hex: result.rawHex)
                        if let rawHex = result.transmission?.rawHex {
                            rawResponse("Data list 2201 raw response", hex: rawHex)
                        }
                    }
                    .font(.subheadline)
                    .accessibilityIdentifier("module-scan-result")
                }

                if let report = bridge.moduleProbeReport[probe] {
                    ShareLink(item: report, subject: Text("Honda/Acura module scan report")) {
                        Label("Share Module Scan", systemImage: "square.and.arrow.up")
                    }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("share-module-scan")
                }
            }
        }
    }

    private var pcmReadings: some View {
        let snapshot = bridge.pcmReadingsSnapshot
        return section("Oil warning and knock readings") {
            VStack(alignment: .leading, spacing: 8) {
                if snapshot?.oilWarningActive == nil && snapshot?.knock == nil {
                    Text(vehicle.isAdapterConnected
                         ? "Use Scan module above to collect these PCM readings."
                         : "Connect to FIXD to scan for these readings.")
                        .font(.subheadline)
                        .foregroundStyle(GarageTheme.mutedText)
                }
                if let snapshot {
                    Text(snapshot.referenceSource)
                        .font(.caption.monospaced())
                        .foregroundStyle(GarageTheme.accent)
                    if let knockReply = snapshot.knockReplyDescription {
                        Text(knockReply)
                            .font(.caption)
                            .foregroundStyle(GarageTheme.mutedText)
                    }
                }
                ForEach(HondaPCMReadingField.allCases) { field in
                    let value = field.value(in: snapshot).map { text in
                        field.unit.isEmpty ? text : "\(text) \(field.unit)"
                    }
                    LabeledContent(field.rawValue) {
                        Text(value ?? "Unavailable")
                            .monospacedDigit()
                            .foregroundStyle(value == nil ? GarageTheme.mutedText : GarageTheme.accent)
                    }
                    .font(.subheadline)
                    if field == .oilWarning {
                        Text(HondaPCMReadingField.oilVerificationNote)
                            .font(.caption)
                            .foregroundStyle(GarageTheme.mutedText)
                    }
                }
                Text(HondaPCMReadingField.knockReferenceNote)
                    .font(.caption)
                    .foregroundStyle(GarageTheme.mutedText)
            }
        }
    }

    private var pcmOilAndKnockCapture: some View {
        DisclosureGroup("Oil switch and knock capture") {
            VStack(alignment: .leading, spacing: 8) {
                Text("Record the parked condition and dash light observation to compare with the PCM oil warning reading. This capture also collects VTEC switch evidence. Pressure in PSI requires a separate measurement.")
                    .font(.caption)
                    .foregroundStyle(GarageTheme.mutedText)

                Picker("Parked operating condition", selection: $pcmCaptureCondition) {
                    Text("Select condition").tag(nil as FIXDLiveSession.PCMCaptureCondition?)
                    ForEach(FIXDLiveSession.PCMCaptureCondition.allCases) { condition in
                        Text(condition.rawValue).tag(Optional(condition))
                    }
                }
                .pickerStyle(.menu)
                .accessibilityIdentifier("pcm-capture-condition")

                Picker("Oil warning light observed", selection: $pcmOilWarningLamp) {
                    ForEach(FIXDLiveSession.OilWarningLamp.allCases) { lamp in
                        Text(lamp.rawValue).tag(lamp)
                    }
                }
                .pickerStyle(.menu)
                .accessibilityIdentifier("pcm-oil-warning-lamp")
                .onChange(of: pcmCaptureCondition) { _, _ in
                    pcmOilWarningLamp = .notRecorded
                }

                Button("Capture dash light and VTEC evidence", systemImage: "waveform.path") {
                    guard let condition = pcmCaptureCondition else { return }
                    bridge.capturePCMData(condition: condition, oilWarningLamp: pcmOilWarningLamp)
                    pcmCaptureCondition = nil
                    pcmOilWarningLamp = .notRecorded
                }
                .buttonStyle(.bordered)
                .disabled(!bridge.canStartModuleProbe || pcmCaptureCondition == nil)
                .accessibilityIdentifier("capture-pcm-data")

                Text("Use Share Module Scan after each capture to save its condition, lamp observation, and results before the next scan.")
                    .font(.caption)
                    .foregroundStyle(GarageTheme.mutedText)
            }
            .padding(.top, 6)
        }
        .accessibilityIdentifier("pcm-oil-knock-capture")
    }

    private var shawdKLineCheck: some View {
        section("SH-AWD · pin 7 K-line") {
            VStack(alignment: .leading, spacing: 12) {
                Text("The direct CAN and standard K-line checks have yet to return verified SH-AWD data from this MDX.")
                    .font(.subheadline)
                    .foregroundStyle(GarageTheme.mutedText)
                Text("The Honda DIAG-H wake sequence requires verified raw K-line hardware and vehicle communication.")
                    .font(.caption)
                    .foregroundStyle(GarageTheme.mutedText)
                Text("Park the vehicle and turn the ignition on before the check.")
                    .font(.caption)
                    .foregroundStyle(GarageTheme.mutedText)

                if vehicle.isAdapterConnected {
                    Button("Check K-line compatibility", systemImage: "magnifyingglass") {
                        bridge.scanSHAWDKLine()
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!bridge.canStartModuleProbe)
                    .accessibilityIdentifier("scan-shawd-kline")
                } else {
                    Button("Connect to FIXD", systemImage: "antenna.radiowaves.left.and.right", action: onOpenAdapter)
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("connect-shawd-kline")
                }

                if let status = bridge.shawdKLineStatus {
                    Text(status)
                        .font(.subheadline.weight(.medium))
                        .accessibilityIdentifier("shawd-kline-status")
                }
                if vehicle.isAdapterConnected && !bridge.canStartModuleProbe && vehicle.isMonitoring {
                    Text("Stop live readings before starting the K-line check.")
                        .font(.caption)
                        .foregroundStyle(GarageTheme.mutedText)
                }

                if let report = bridge.shawdKLineReport {
                    ShareLink(item: report, subject: Text("SH-AWD K-line compatibility report")) {
                        Label("Share K-line Check", systemImage: "square.and.arrow.up")
                    }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("share-shawd-kline")
                }

                Divider()
                SHAWDWakeCaptureValidator()
            }
        }
    }

    private func rawResponse(_ title: String, hex: String) -> some View {
        DisclosureGroup(title) {
            Text(verbatim: hex)
                .font(.caption.monospaced())
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 4)
        }
    }

    private var engineReadings: some View {
        section("Standard OBD-II readings") {
            VStack(alignment: .leading, spacing: 12) {
                let metrics = DemoMetric.allCases.filter { !vehicle.readings(for: $0).isEmpty }
                if metrics.isEmpty {
                    Text("Connect to FIXD and start monitoring to see supported readings.")
                        .font(.subheadline)
                        .foregroundStyle(GarageTheme.mutedText)
                }

                ForEach(metrics) { metric in
                    if metric != metrics.first { Divider() }
                    ForEach(vehicle.readings(for: metric)) { reading in
                        LabeledContent {
                            Text("\(metric.display(reading.value)) \(metric.unit)")
                                .monospacedDigit()
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(metric.title)
                                ecuLabel(reading.ecu)
                            }
                        }
                    }
                }
            }
        }
    }

    private var engineTroubleCodes: some View {
        section("Standard OBD-II trouble codes") {
            VStack(alignment: .leading, spacing: 12) {
                let groups = vehicle.troubleCodes
                if groups.isEmpty {
                    Text("Run a vehicle scan to check for trouble codes.")
                        .font(.subheadline)
                        .foregroundStyle(GarageTheme.mutedText)
                }

                ForEach(groups) { group in
                    if group.id != groups.first?.id { Divider() }
                    VStack(alignment: .leading, spacing: 8) {
                        Text(group.title)
                            .font(.subheadline.weight(.semibold))
                        if let status = group.status {
                            Text(status)
                                .font(.caption)
                                .foregroundStyle(GarageTheme.mutedText)
                        }
                        ForEach(group.ecus) { ecu in
                            VStack(alignment: .leading, spacing: 4) {
                                ecuLabel(ecu.id)
                                if let unavailable = ecu.unavailableReason {
                                    Text(unavailable)
                                        .foregroundStyle(GarageTheme.mutedText)
                                } else if ecu.codes.isEmpty {
                                    Text("No codes returned")
                                        .foregroundStyle(GarageTheme.mutedText)
                                } else {
                                    VehicleTroubleCodeList(codes: ecu.codes)
                                }
                            }
                            .font(.subheadline)
                            .accessibilityElement(children: .combine)
                        }
                    }
                }
            }
        }
    }

    private func ecuLabel(_ identifier: String) -> some View {
        Text("ECU " + identifier)
            .font(.caption.monospaced())
            .foregroundStyle(GarageTheme.mutedText)
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.headline)
            GaragePanel(content: content)
        }
    }

    private func items(_ title: String, values: [String], status: String) -> some View {
        section(title) {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(values, id: \.self) { value in
                    if value != values.first {
                        Divider()
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text(value)
                            .font(.subheadline.weight(.semibold))
                        Text(status)
                            .font(.caption)
                            .foregroundStyle(GarageTheme.mutedText)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }
}

# Garage Signal OBD

An independent native iOS diagnostics project built with SwiftUI and CoreBluetooth.

Garage Signal opens in Vehicle mode. On iPhone, a matched FIXD adapter can start a read-only scan or poll standard OBD-II readings from responding ECUs. The Dashboard and Signals show the latest vehicle readings by ECU, with timestamps and availability states. Demo mode shows simulated readings, and Drive Logs records and exports demo sessions.

The module browser gives the engine/PCM, automatic transmission, SH-AWD, ABS/VSA, and other systems separate status pages. Vehicle testing has confirmed live standard RPM through FIXD on iPhone. The scan includes engine oil temperature and ECU-reported module voltage when each responder advertises support. It includes model-specific descriptions for selected 2011 Acura MDX VTEC and torque converter trouble codes.

The module pages support targeted read-only CAN requests and retain shareable traces. Module scans request a longer adapter receive window and log adapter acknowledgments, elapsed time, and ISO-TP payload progress. The separate PCM output comparison can repeat an incomplete read once with spaces enabled in the adapter's text output. The report captures both attempts. Ordinary PCM scans use compact output. The app restores standard settings after a completed exchange and closes the diagnostic connection if the adapter stops responding. When the automatic transmission replies with its identification and a complete Honda data list, the app shows a timestamped snapshot of fluid temperature, engine RPM, and both shaft speeds. The decoder uses a Honda family reference layout and awaits independent vehicle cross-checks.

Acura's 2011 MDX service manual shows a factory K-line diagnostic connection on DLC pin 7 for SH-AWD, ABS/VSA, TPMS, and SRS. Acura lists the instrument cluster in the body electrical diagnostic menu. The app's direct CAN probes for these modules check candidate routes. A K-line scan requires an adapter that supports the vehicle's session and a verified read transaction. [Acura DLC circuit troubleshooting](https://charm.li/Acura/2011/MDX%20V6-3.7L/Repair%20and%20Diagnosis/Powertrain%20Management/Computers%20and%20Control%20Systems/Data%20Link%20Connector/Testing%20and%20Inspection/) · [Acura body electrical diagnostics](https://charm.li/Acura/2011/MDX%20V6-3.7L/Repair%20and%20Diagnosis/Powertrain%20Management/Computers%20and%20Control%20Systems/Information%20Bus/Testing%20and%20Inspection/Component%20Tests%20and%20General%20Diagnostics/Troubleshooting%20-%20B-CAN%20System%20Diagnosis%20Test%20Mode%20A/)

The SH-AWD screen also has a standard K-line compatibility check. It confirms and closes the existing CAN link, resetting adapter settings if the close command is unsupported. It requests forced ISO 14230-4 fast init and sends one generic read-only OBD-II request after the adapter acknowledges protocol selection. It checks the adapter protocol after the request and verifies response addressing, length, and checksum before restoring normal adapter settings and confirming CAN communication. The SH-AWD screen also shows the legacy Honda DIAG-H wake candidate and validates the length and zero-sum checksum of raw capture bytes offline. The validator distinguishes the wake echo from a framed reply. A valid frame does not identify an ECU. Transmitting the candidate requires verified raw K-line control and vehicle-specific initialization. [DIAG-H reference](https://github.com/huhwhatbruh/HondaDiagnosticSuite/blob/main/hondascan/src/diagh.rs)

PCM reports include receive notification sizes and the adapter prompt position. After an incomplete PCM reply, the app observes late Bluetooth bytes for 200 ms. Those bytes stay in the report and outside the diagnostic parser. If FIXD never sends a prompt, the PCM report preserves the first 512 received bytes as unfinished adapter output.

Separate PCM and transmission actions run fixed, read-only CAN tests. The PCM action reads identifiers 2600 and 2660 with the same addressing and receive settings as 2661. The transmission action uses its established 2200 and 2201 exchange as the baseline for candidate solenoid and switch reads 2220 and 2221. A valid candidate reply requires the expected responder, response identifier, and complete payload length. The shareable report records each attempt and CAN restore. Candidate data stays raw pending on-vehicle validation.

Scan module in Engine and PCM collects oil warning and knock readings from the PCM. The same screen offers a separate parked capture that adds the VTEC read and the dash-light observation. The saved report records the selected engine condition, dash oil warning light observation, the 2661 oil-switch candidate bit when validated on the received CAN sequence, and separate fixed 2612 and 2662 read attempts. Engine and PCM and Signals show a dated oil pressure warning snapshot from the validated 2661 bit after 2600 confirms the tested MDX PCM signature. The two states corresponded to the dash light in the ignition-on, engine-off and idle captures. A conflicting dash observation leaves the state unavailable. The same snapshot shows reference knock advance, retard, and control factor when the 2662 bytes validate up to those fields. Knock field mapping still needs an independent vehicle comparison. Unfinished frames are identified in the capture, and torque or engine health is not inferred.

Collect extended knock data adds PCM knock circuit and cylinder retard test reads (2665 and 2694). Share Module Scan shows raw bytes by offset, missing fields, and Honda reference labels for these records and 2662. The automatic transmission data tests also report raw selector, pressure-switch, and solenoid fields in 2201, 2220, 2221, and the candidate 2240 lockup record. Live rear differential data still requires a verified SH-AWD diagnostic session.

If the extended PCM read delivers 55 of the 57 announced bytes, the app can compare the reply with the adapter's default CAN receive filter. It first checks whether PCM identification still works with that filter. It logs both 2662 replies, including how many bytes arrived, and requires a complete response from the expected PCM to report recovery.

DiagnosticsCore decodes complete SAE J1979 service 01 payloads. Replay tests exercise RPM, vehicle speed, coolant, paged capabilities, oil temperature, module voltage, ignition advance, and both banks of fuel trims.

## Remote diagnostics

Open **Diagnostics → Remote Tests**, enter the relay's HTTPS URL and phone token, connect FIXD, and start the session while parked. The operator can request a vehicle snapshot, extended PCM scan, transmission scan, or misfire monitor one at a time. Scan reports go to the session relay. The Windows operator commands and setup are in the [live test relay guide](tools/live-test/README.md).

The session stays paired when navigating in Garage Signal or switching apps. Remote tests can start from any screen while Garage Signal is active. Polling pauses when the app is inactive and resumes automatically with the same credentials when it becomes active. The phone keeps credentials in the iOS Keychain until the session expires or you select **Stop Remote Tests**.

Garage Signal declares iOS Bluetooth central background mode and remembers a previously verified FIXD on this device. iOS can keep the connection active, restore it, or attempt to reconnect after a link loss. **Disconnect** forgets the adapter. Background radio and processing time are controlled by iOS.

## Build

On macOS with Xcode and XcodeGen installed, run the following from this checkout.

```sh
swift test --package-path ios/DiagnosticsCore
cd ios
xcodegen generate
open GarageSignal.xcodeproj
```

The macOS workflow generates the project, runs the decoder tests, and compiles the app for iOS with signing disabled.

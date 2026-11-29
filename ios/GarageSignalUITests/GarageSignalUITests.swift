import XCTest

final class GarageSignalUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testDashboardAndSignalSearch() {
        let app = XCUIApplication()
        app.launch()

        XCTAssertTrue(app.staticTexts["2011 Acura MDX"].waitForExistence(timeout: 10))
        app.buttons["edit-gauges"].tap()
        XCTAssertTrue(app.navigationBars["Dashboard gauges"].waitForExistence(timeout: 5))
        app.buttons["Done"].tap()

        app.tabBars.buttons["Signals"].tap()
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText("engine oil pressure")
        let measurement = app.descendants(matching: .any).matching(identifier: "Engine oil pressure").firstMatch
        XCTAssertTrue(measurement.waitForExistence(timeout: 5))
        XCTAssertTrue(measurement.label.contains("Unavailable"))
    }

    @MainActor
    func testAcuraModulesAndReadOnlyServiceGate() {
        let app = XCUIApplication()
        app.launch()

        app.tabBars.buttons["Diagnostics"].tap()
        app.buttons["2011 Acura MDX modules"].tap()
        let moduleList = app.navigationBars["Vehicle modules"]
        XCTAssertTrue(moduleList.waitForExistence(timeout: 5))
        app.buttons["pcm"].tap()
        let pcm = app.navigationBars["Engine and PCM"]
        XCTAssertTrue(pcm.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["connect-module-fixd"].exists)
        XCTAssertFalse(app.buttons["compare-pcm-output"].exists)
        XCTAssertFalse(app.buttons["test-module-reads"].exists)
        let misfireConnect = app.buttons["connect-misfire-fixd"]
        for _ in 0..<4 where !misfireConnect.isHittable {
            app.scrollViews.firstMatch.swipeUp()
        }
        XCTAssertTrue(misfireConnect.isHittable)
        XCTAssertFalse(app.buttons["read-misfire-counts"].exists)
        XCTAssertFalse(app.buttons["share-misfire-scan"].exists)
        pcm.buttons.firstMatch.tap()
        XCTAssertTrue(moduleList.waitForExistence(timeout: 5))

        app.buttons["transmission"].tap()
        let transmission = app.navigationBars["Automatic transmission"]
        XCTAssertTrue(transmission.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["connect-module-fixd"].exists)
        XCTAssertFalse(app.buttons["test-module-reads"].exists)
        transmission.buttons.firstMatch.tap()
        XCTAssertTrue(moduleList.waitForExistence(timeout: 5))

        app.buttons["shawd"].tap()
        XCTAssertTrue(app.navigationBars["SH-AWD"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Vehicle support unverified"].exists)
        let routeDescription = "Acura documents a diagnostic connection on K-line (DLC pin 7). The scan below checks the CAN route."
        XCTAssertTrue(app.staticTexts[routeDescription].exists)
        XCTAssertTrue(app.buttons["connect-module-fixd"].exists)
        XCTAssertFalse(app.buttons["scan-module"].exists)
        XCTAssertFalse(app.buttons["share-module-scan"].exists)

        let kLineConnect = app.buttons["connect-shawd-kline"]
        for _ in 0..<4 where !kLineConnect.isHittable {
            app.scrollViews.firstMatch.swipeUp()
        }
        XCTAssertTrue(kLineConnect.isHittable)
        XCTAssertFalse(app.buttons["scan-shawd-kline"].exists)
        XCTAssertFalse(app.buttons["share-shawd-kline"].exists)
        kLineConnect.tap()
        let inspector = app.navigationBars["Bluetooth Inspector"]
        XCTAssertTrue(inspector.waitForExistence(timeout: 8))
        inspector.buttons.firstMatch.tap()
        app.buttons["Honda/Acura service functions"].tap()
        XCTAssertTrue(app.navigationBars["Service Functions"].waitForExistence(timeout: 5))
        let reset = app.descendants(matching: .any).matching(identifier: "PCM learned-value reset").firstMatch
        XCTAssertTrue(reset.waitForExistence(timeout: 5))
        XCTAssertTrue(reset.label.contains("Unavailable"))
        XCTAssertFalse(app.buttons["PCM learned-value reset"].exists)
    }

    @MainActor
    func testSHAWDWakeCaptureFindsAnEchoWithoutAnAdapter() {
        let app = XCUIApplication()
        app.launch()
        app.tabBars.buttons["Diagnostics"].tap()
        app.buttons["2011 Acura MDX modules"].tap()
        XCTAssertTrue(app.navigationBars["Vehicle modules"].waitForExistence(timeout: 5))
        app.buttons["shawd"].tap()
        XCTAssertTrue(app.navigationBars["SH-AWD"].waitForExistence(timeout: 5))

        let disclosure = app.buttons["Validate Honda wake capture"]
        for _ in 0..<4 where !disclosure.isHittable {
            app.scrollViews.firstMatch.swipeUp()
        }
        XCTAssertTrue(disclosure.isHittable)
        disclosure.tap()

        let input = app.descendants(matching: .any).matching(identifier: "shawd-wake-capture-input").firstMatch
        for _ in 0..<4 where !input.isHittable {
            app.scrollViews.firstMatch.swipeUp()
        }
        XCTAssertTrue(input.isHittable)
        input.tap()
        input.typeText("FE 04 91 6D")

        let validate = app.buttons["validate-shawd-wake-capture"]
        for _ in 0..<4 where !validate.isHittable {
            app.scrollViews.firstMatch.swipeUp()
        }
        XCTAssertTrue(validate.isHittable)
        validate.tap()
        let result = app.staticTexts["shawd-wake-capture-result"]
        XCTAssertTrue(result.waitForExistence(timeout: 5))
        XCTAssertEqual(result.label, "Wake echo only.")
        XCTAssertFalse(app.buttons["scan-shawd-kline"].exists)
    }

    @MainActor
    func testTransmissionGaugesWaitForAScan() {
        let app = XCUIApplication()
        app.launch()
        app.tabBars.buttons["Diagnostics"].tap()
        app.buttons["2011 Acura MDX modules"].tap()
        XCTAssertTrue(app.navigationBars["Vehicle modules"].waitForExistence(timeout: 5))
        app.buttons["transmission"].tap()
        XCTAssertTrue(app.navigationBars["Automatic transmission"].waitForExistence(timeout: 5))

        let atf = app.descendants(matching: .any).matching(identifier: "transmission-gauge-atf").firstMatch
        for _ in 0..<4 where !atf.isHittable {
            app.scrollViews.firstMatch.swipeUp()
        }
        XCTAssertTrue(atf.isHittable)
        XCTAssertEqual(atf.value as? String, "Unavailable")
    }

    @MainActor
    func testLiveScanRequiresAnIdentifiedAdapter() {
        let app = XCUIApplication()
        app.launch()

        app.tabBars.buttons["Diagnostics"].tap()
        app.buttons["Scan a vehicle with FIXD"].tap()
        let inspector = app.navigationBars["Bluetooth Inspector"]
        XCTAssertTrue(inspector.waitForExistence(timeout: 8))
        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertTrue(inspector.waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["Scan Nearby"].exists)
        XCTAssertFalse(app.buttons["Scan Vehicle"].exists)
        XCTAssertFalse(app.buttons["Start Live Readings"].exists)
        XCTAssertFalse(app.buttons["Stop Live Readings"].exists)
        XCTAssertFalse(app.buttons["Disconnect"].exists)
    }

    @MainActor
    func testDemoRecordingPersistsAndCanBeExported() {
        let app = XCUIApplication()
        app.launch()

        app.tabBars.buttons["Drive Logs"].tap()
        let start = app.buttons["record-demo"]
        XCTAssertTrue(start.waitForExistence(timeout: 5))
        start.tap()
        let savedSample = app.staticTexts.containing(NSPredicate(format: "label MATCHES %@", "^[1-9][0-9]* samples saved$")).firstMatch
        XCTAssertTrue(savedSample.waitForExistence(timeout: 8))
        app.buttons["save-demo"].tap()
        XCTAssertTrue(app.buttons.matching(identifier: "export-demo").firstMatch.waitForExistence(timeout: 5))

        app.terminate()
        app.launch()
        app.tabBars.buttons["Drive Logs"].tap()
        XCTAssertTrue(app.buttons.matching(identifier: "export-demo").firstMatch.waitForExistence(timeout: 5))
    }

    @MainActor
    func testVehicleAndDemoRemainDistinctSources() {
        let app = XCUIApplication()
        app.launch()

        let connect = app.buttons["connect-vehicle"]
        XCTAssertTrue(connect.waitForExistence(timeout: 8))
        XCTAssertFalse(app.staticTexts["Simulated telemetry"].exists)
        connect.tap()
        XCTAssertTrue(app.navigationBars["Bluetooth Inspector"].waitForExistence(timeout: 8))
        app.tabBars.buttons["Dashboard"].tap()
        app.buttons["Demo"].tap()
        XCTAssertTrue(app.staticTexts["Simulated telemetry"].waitForExistence(timeout: 5))
        XCTAssertFalse(connect.exists)

        app.tabBars.buttons["Signals"].tap()
        XCTAssertTrue(app.navigationBars["Signals"].waitForExistence(timeout: 5))
        let demoStatus = app.staticTexts["Simulated telemetry"]
        let vehicleStatus = app.descendants(matching: .any).matching(identifier: "vehicle-telemetry-status").firstMatch
        XCTAssertTrue(demoStatus.waitForExistence(timeout: 5))
        XCTAssertFalse(vehicleStatus.exists)

        let sourcePicker = app.segmentedControls["telemetry-source"]
        let vehicleOption = sourcePicker.exists ? sourcePicker.buttons["Vehicle"] : app.buttons["Vehicle"]
        XCTAssertTrue(vehicleOption.isHittable, app.debugDescription)
        vehicleOption.tap()
        XCTAssertTrue(vehicleStatus.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(demoStatus.exists, app.debugDescription)
    }
}

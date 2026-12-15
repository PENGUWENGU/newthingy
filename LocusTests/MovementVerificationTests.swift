import CoreLocation
import XCTest

final class MovementVerificationTests: XCTestCase {

    // MARK: - 1. Stationary Scenario

    func testStationaryScenarioHoldAndZeroSpeedPayload() {
        let anchor = CLLocationCoordinate2D(latitude: 37.7749, longitude: -122.4194)
        let report = MovementScenarioVerifier.runStationaryScenario(anchor: anchor, tickCount: 20, intervalSeconds: 2.5)

        XCTAssertTrue(report.passed, "Stationary audit failed: \(report.failureReasons)")
        XCTAssertEqual(report.sampleCount, 21)
        XCTAssertEqual(report.nonMonotonicTimestampCount, 0)
        XCTAssertEqual(report.invalidCoordinateCount, 0)
        XCTAssertEqual(report.failedInjectionCount, 0)
        XCTAssertLessThanOrEqual(report.meanDerivedMPH, 0.25)
        XCTAssertLessThanOrEqual(report.maxDerivedMPH, 0.5)

        // Verify TelemetryPayload can faithfully represent 0.0 m/s / 0.0 mph when stationary
        let engine = RouteSimulationEngine()
        let stationaryPayload = engine.generateTelemetryPayload(
            rawCoordinate: anchor,
            headingDegrees: 45.0,
            speedMPS: 0.0,
            travelMode: .walk
        )
        XCTAssertEqual(stationaryPayload.speedMPS, 0.0, accuracy: 1e-9)
        XCTAssertEqual(stationaryPayload.speedMPH, 0.0, accuracy: 1e-9)
        XCTAssertEqual(stationaryPayload.coordinate.latitude, anchor.latitude, accuracy: 1e-9)
        XCTAssertEqual(stationaryPayload.coordinate.longitude, anchor.longitude, accuracy: 1e-9)
        XCTAssertEqual(stationaryPayload.stateTitle, "Stationary")
    }

    // MARK: - 2. Walking Scenario (Preset & Custom Speed)

    func testWalkingScenarioProducesConsistentDerivedMPHAndSmoothHeading() {
        let start = CLLocationCoordinate2D(latitude: 37.3349, longitude: -122.0090)
        let report = MovementScenarioVerifier.runWalkingScenario(start: start, ticks: 50, stepSeconds: 1.0)

        XCTAssertTrue(report.passed, "Walking audit failed: \(report.failureReasons)")
        XCTAssertGreaterThan(report.totalDisplacementMeters, 25.0)
        XCTAssertGreaterThanOrEqual(report.meanDerivedMPH, 1.0)
        XCTAssertLessThanOrEqual(report.meanDerivedMPH, 2.3)
        XCTAssertEqual(report.discontinuityCount, 0)
        XCTAssertEqual(report.nonMonotonicTimestampCount, 0)
    }

    func testCustomBriskWalkingSpeedIsRespected() {
        let engine = RouteSimulationEngine(speedVarianceRangeMPH: 1.0)
        engine.enableRandomSpeedFluctuations = false
        let briskMPS = SpeedUnit.mph.toMPS(3.2) // ~1.43 m/s
        engine.reset(initialSpeedMPS: briskMPS, initialHeading: 0.0)

        var lastSpeed = 0.0
        for _ in 0..<10 {
            lastSpeed = engine.computeNextSpeed(
                baseSpeedMPS: briskMPS,
                travelMode: .walk,
                turnAngleDegrees: 0.0,
                elapsedSeconds: 1.0
            )
        }
        let mph = SpeedUnit.mph.fromMPS(lastSpeed)
        XCTAssertGreaterThan(mph, 2.8, "Custom 3.2 mph walking speed should not be crushed down to 2.0 mph")
        XCTAssertLessThan(mph, 3.6)
    }

    // MARK: - 3. Driving Scenario + Cornering + Red-Light Dwell Stop

    func testDrivingScenarioWithCorneringAndDwellHold() {
        let start = CLLocationCoordinate2D(latitude: 37.7749, longitude: -122.4194)
        let corner = RouteSimulationEngine.offsetCoordinate(start, eastMeters: 0, northMeters: 500)
        let finish = RouteSimulationEngine.offsetCoordinate(corner, eastMeters: 500, northMeters: 0)
        let plan = RoutePlaybackPlan(coordinates: RouteBuilder.sample(coordinates: [start, corner, finish], every: 12.0))
        var playback = RoutePlaybackState(plan: plan)

        let engine = RouteSimulationEngine(speedVarianceRangeMPH: 3.0)
        engine.reset(initialSpeedMPS: TravelMode.drive.baseSpeed, initialHeading: playback.currentHeadingDegrees)
        engine.enableRandomSpeedFluctuations = true
        engine.enableGPSJitter = true

        let sink = RecordingLocationSink()
        let auditor = LocationPipelineAuditor()
        let t0 = Date(timeIntervalSince1970: 1_750_005_000)

        var currentTime = t0
        var stopExecuted = false

        let initOk = sink.transmitCoordinate(latitude: start.latitude, longitude: start.longitude, at: currentTime)
        auditor.recordTransmission(
            coordinate: start,
            timestamp: currentTime,
            intendedSpeedMPS: TravelMode.drive.baseSpeed,
            intendedCourseDegrees: 0,
            activity: .driving,
            injectionSucceeded: initOk
        )

        var minCornerMPH = Double.infinity

        for _ in 0..<80 {
            if playback.isFinished { break }
            currentTime = currentTime.addingTimeInterval(1.0)

            // Inject a 10-second stationary traffic-light hold mid-route
            if !stopExecuted && playback.currentCoordinate.latitude > start.latitude + 0.0025 {
                stopExecuted = true
                let holdCoord = playback.currentCoordinate
                for holdTick in 0..<10 {
                    let holdTime = currentTime.addingTimeInterval(Double(holdTick))
                    let holdPayload = engine.generateTelemetryPayload(
                        rawCoordinate: holdCoord,
                        headingDegrees: playback.currentHeadingDegrees,
                        speedMPS: 0.0,
                        travelMode: .drive,
                        stateTitle: "Traffic Light"
                    )
                    let ok = sink.transmitCoordinate(
                        latitude: holdPayload.coordinate.latitude,
                        longitude: holdPayload.coordinate.longitude,
                        at: holdTime
                    )
                    let rec = auditor.recordTransmission(
                        coordinate: holdPayload.coordinate,
                        timestamp: holdTime,
                        intendedSpeedMPS: 0.0,
                        intendedCourseDegrees: holdPayload.courseDegrees,
                        activity: .stationary,
                        injectionSucceeded: ok
                    )
                    if holdTick > 0 {
                        XCTAssertEqual(rec.derivedSpeedMPH, 0.0, accuracy: 0.05)
                    }
                }
                currentTime = currentTime.addingTimeInterval(10.0)
            }

            let speed = engine.computeNextSpeed(
                baseSpeedMPS: TravelMode.drive.baseSpeed,
                travelMode: .drive,
                turnAngleDegrees: playback.upcomingTurnAngleDegrees,
                elapsedSeconds: 1.0
            )
            let step = playback.advance(byMeters: speed * 1.0)
            let telemetry = engine.generateTelemetryPayload(
                rawCoordinate: step.coordinate,
                headingDegrees: step.headingDegrees,
                speedMPS: speed,
                travelMode: .drive
            )

            let ok = sink.transmitCoordinate(
                latitude: telemetry.coordinate.latitude,
                longitude: telemetry.coordinate.longitude,
                at: currentTime
            )
            let record = auditor.recordTransmission(
                coordinate: telemetry.coordinate,
                timestamp: currentTime,
                intendedSpeedMPS: telemetry.speedMPS,
                intendedCourseDegrees: telemetry.courseDegrees,
                activity: .driving,
                injectionSucceeded: ok
            )

            if step.upcomingTurnAngleDegrees > 60 {
                minCornerMPH = min(minCornerMPH, record.intendedSpeedMPH)
            }
        }

        let report = auditor.evaluate(
            scenarioName: "Driving + Traffic Light Dwell",
            expectedMinMeanMPH: 15.0,
            expectedMaxMeanMPH: 42.0,
            maxAllowedStepSpeedMPH: 52.0,
            allowZeroMovement: false
        )
        XCTAssertTrue(report.passed, "Driving + dwell audit failed: \(report.failureReasons)")
        XCTAssertTrue(stopExecuted, "Traffic light dwell should have triggered")
        XCTAssertGreaterThan(report.totalDisplacementMeters, 804.67, "Must exceed 0.5-mile Life360 drive threshold")
        XCTAssertEqual(sink.transmissions.count, report.sampleCount)
        XCTAssertLessThan(minCornerMPH, 30.0)
    }

    func testUnifiedScenarioVerifierPassesAllBuiltInScenarios() {
        let reports = MovementScenarioVerifier.runAllScenarios()
        XCTAssertEqual(reports.count, 3)
        for report in reports {
            XCTAssertTrue(report.passed, "\(report.scenarioName) failed: \(report.failureReasons)")
        }
    }

    // MARK: - 4. Joystick Anchor Isolation (Zero Compounding Jitter Drift)

    func testJoystickAnchorSeparationPreventsNoiseCompounding() {
        let start = CLLocationCoordinate2D(latitude: 37.7749, longitude: -122.4194)
        let engine = RouteSimulationEngine(speedVarianceRangeMPH: 1.0)
        engine.enableGPSJitter = true

        var anchor = start
        var transmittedPoints: [CLLocationCoordinate2D] = []

        // Move straight North at 10 m/s for 30 seconds
        for _ in 0..<30 {
            anchor = RouteSimulationEngine.offsetCoordinate(anchor, eastMeters: 0.0, northMeters: 10.0)
            let noisy = engine.generateTelemetryPayload(
                rawCoordinate: anchor,
                headingDegrees: 0.0,
                speedMPS: 10.0,
                travelMode: .drive
            )
            transmittedPoints.append(noisy.coordinate)
        }

        let expectedEnd = RouteSimulationEngine.offsetCoordinate(start, eastMeters: 0.0, northMeters: 300.0)
        let anchorError = RouteSimulationEngine.haversineDistance(from: anchor, to: expectedEnd)
        XCTAssertEqual(anchorError, 0.0, accuracy: 0.2, "True anchor must not accumulate multipath jitter drift")

        let transmittedError = RouteSimulationEngine.haversineDistance(from: transmittedPoints.last!, to: expectedEnd)
        XCTAssertLessThan(transmittedError, 1.5, "Transmitted point must remain bounded around true anchor")
    }

    // MARK: - 5. Verifier Negative / Defect-Detection Tests

    func testAuditorDetectsTimestampRegressionTeleportAndStall() {
        let p0 = CLLocationCoordinate2D(latitude: 37.7749, longitude: -122.4194)
        let pTeleport = CLLocationCoordinate2D(latitude: 37.8749, longitude: -122.4194) // ~11.1 km jump in 1s!
        let t0 = Date(timeIntervalSince1970: 1_750_010_000)

        let auditor = LocationPipelineAuditor()
        auditor.recordTransmission(
            coordinate: p0,
            timestamp: t0,
            intendedSpeedMPS: 15.0,
            intendedCourseDegrees: 0,
            activity: .driving,
            injectionSucceeded: true
        )
        // Same/earlier timestamp & massive jump
        auditor.recordTransmission(
            coordinate: pTeleport,
            timestamp: t0.addingTimeInterval(0.0),
            intendedSpeedMPS: 15.0,
            intendedCourseDegrees: 0,
            activity: .driving,
            injectionSucceeded: false
        )
        // Next tick jumps at 11.1 km/s (~24,800 mph)
        auditor.recordTransmission(
            coordinate: p0,
            timestamp: t0.addingTimeInterval(1.0),
            intendedSpeedMPS: 15.0,
            intendedCourseDegrees: 180,
            activity: .driving,
            injectionSucceeded: true
        )

        let report = auditor.evaluate(
            scenarioName: "Injected Defect Check",
            expectedMinMeanMPH: 20.0,
            expectedMaxMeanMPH: 40.0,
            maxAllowedStepSpeedMPH: 100.0,
            allowZeroMovement: false
        )

        XCTAssertFalse(report.passed)
        XCTAssertGreaterThan(report.nonMonotonicTimestampCount, 0)
        XCTAssertGreaterThan(report.failedInjectionCount, 0)
        XCTAssertGreaterThan(report.discontinuityCount, 0)
    }

    // MARK: - 6. OS Protocol Boundary & Observed Snapshot Verification

    func testOSCapabilitiesAndObservedSnapshotHonesty() {
        let props = OSLocationSupportMatrix.dvtLocationProperties
        let transmitted = props.filter(\.transmittedOverDVT).map(\.property)
        XCTAssertEqual(transmitted, ["Coordinate (latitude, longitude)"])

        let dvtUnpopulated = ObservedOSLocationSnapshot(
            coordinate: CLLocationCoordinate2D(latitude: 37.7749, longitude: -122.4194),
            horizontalAccuracy: 5.0,
            speedMPS: -1.0,
            courseDegrees: -1.0,
            timestamp: Date()
        )
        XCTAssertFalse(dvtUnpopulated.hasValidOSSpeed)
        XCTAssertFalse(dvtUnpopulated.hasValidOSCourse)
        XCTAssertNil(dvtUnpopulated.speedMPH)

        let populated = ObservedOSLocationSnapshot(
            coordinate: CLLocationCoordinate2D(latitude: 37.7749, longitude: -122.4194),
            horizontalAccuracy: 5.0,
            speedMPS: 15.65,
            courseDegrees: 90.0,
            timestamp: Date()
        )
        XCTAssertTrue(populated.hasValidOSSpeed)
        XCTAssertTrue(populated.hasValidOSCourse)
        XCTAssertEqual(populated.speedMPH ?? 0.0, 35.0, accuracy: 0.1)
    }
}

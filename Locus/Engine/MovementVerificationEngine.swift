import CoreLocation
import Foundation

// MARK: - Activity & OS Protocol Capability Model

public enum MovementActivityKind: String, Codable, Equatable, CaseIterable, Sendable {
    case stationary = "Stationary"
    case walking = "Walking"
    case sidewalk = "Sidewalk"
    case running = "Running"
    case cycling = "Cycling"
    case bus = "Bus"
    case driving = "Driving"

    public init(travelMode: TravelMode, isStationary: Bool = false) {
        if isStationary {
            self = .stationary
            return
        }
        switch travelMode {
        case .walk: self = .walking
        case .sidewalk: self = .sidewalk
        case .run: self = .running
        case .cycle: self = .cycling
        case .bus: self = .bus
        case .drive: self = .driving
        }
    }
}

/// Documents the exact boundary between Locus's internal kinematics, Apple's DVT RPC transport
/// (`idevice` `location_simulation_set`), and iOS `CoreLocation` / `CoreMotion` APIs.
public struct OSLocationSupportMatrix: Equatable {
    public struct PropertyStatus: Identifiable, Equatable {
        public var id: String { property }
        public let property: String
        public let simulatedInternally: Bool
        public let transmittedOverDVT: Bool
        public let supportedByIOSLocationManager: Bool
        public let detail: String
    }

    public static let dvtLocationProperties: [PropertyStatus] = [
        PropertyStatus(
            property: "Coordinate (latitude, longitude)",
            simulatedInternally: true,
            transmittedOverDVT: true,
            supportedByIOSLocationManager: true,
            detail: "Transmitted directly via location_simulation_set(handle, lat, lon)."
        ),
        PropertyStatus(
            property: "Timestamp (arrival time)",
            simulatedInternally: true,
            transmittedOverDVT: false,
            supportedByIOSLocationManager: true,
            detail: "DVT RPC does not carry a timestamp; iOS locationd stamps arrival Date() when packet arrives."
        ),
        PropertyStatus(
            property: "Speed (m/s & MPH)",
            simulatedInternally: true,
            transmittedOverDVT: false,
            supportedByIOSLocationManager: true,
            detail: "NOT transmitted by DVT location_simulation_set. iOS CLLocation.speed stays -1 or is weakly derived from consecutive (lat, lon) deltas."
        ),
        PropertyStatus(
            property: "Course / Heading (degrees)",
            simulatedInternally: true,
            transmittedOverDVT: false,
            supportedByIOSLocationManager: true,
            detail: "NOT transmitted by DVT location_simulation_set. Downstream apps must infer bearing from displaced points."
        ),
        PropertyStatus(
            property: "Altitude & Accuracies (m)",
            simulatedInternally: true,
            transmittedOverDVT: false,
            supportedByIOSLocationManager: true,
            detail: "NOT transmitted by DVT location_simulation_set. locationd uses synthesized default values."
        ),
        PropertyStatus(
            property: "Activity (CMMotionActivity / Pedometer)",
            simulatedInternally: true,
            transmittedOverDVT: false,
            supportedByIOSLocationManager: false,
            detail: "Hardware IMU/CoreMotion cannot be injected via DVT; a stationary phone still reports Stationary to Life360."
        )
    ]
}

// MARK: - Transport Abstraction

public protocol LocationCoordinateSink: AnyObject {
    @discardableResult
    func transmitCoordinate(latitude: Double, longitude: Double, at timestamp: Date) -> Bool
}

public final class RecordingLocationSink: LocationCoordinateSink {
    public struct Transmission: Equatable {
        public let latitude: Double
        public let longitude: Double
        public let timestamp: Date
    }

    private let lock = NSLock()
    private var records: [Transmission] = []
    public var shouldSucceed: Bool = true

    public init() {}

    @discardableResult
    public func transmitCoordinate(latitude: Double, longitude: Double, at timestamp: Date) -> Bool {
        guard latitude.isFinite, longitude.isFinite,
              (-90.0...90.0).contains(latitude), (-180.0...180.0).contains(longitude) else {
            return false
        }
        lock.lock()
        records.append(Transmission(latitude: latitude, longitude: longitude, timestamp: timestamp))
        let ok = shouldSucceed
        lock.unlock()
        return ok
    }

    public var transmissions: [Transmission] {
        lock.lock()
        defer { lock.unlock() }
        return records
    }

    public func clear() {
        lock.lock()
        records.removeAll()
        lock.unlock()
    }
}

// MARK: - Emitted Sample & OS Observation Audit

public struct EmittedLocationRecord: Identifiable, Equatable, @unchecked Sendable {
    public let id: UUID
    public let sequenceIndex: Int
    public let coordinate: CLLocationCoordinate2D
    public let timestamp: Date
    public let intendedSpeedMPS: Double
    public let intendedCourseDegrees: Double
    public let activity: MovementActivityKind
    public let injectionSucceeded: Bool
    public let rpcLatencyMS: Double
    public let derivedStepMeters: Double
    public let derivedDeltaSeconds: Double
    public let derivedSpeedMPS: Double

    public var intendedSpeedMPH: Double { intendedSpeedMPS * 2.236936 }
    public var derivedSpeedMPH: Double { derivedSpeedMPS * 2.236936 }

    public static func == (lhs: EmittedLocationRecord, rhs: EmittedLocationRecord) -> Bool {
        lhs.id == rhs.id
            && lhs.sequenceIndex == rhs.sequenceIndex
            && lhs.coordinate.latitude == rhs.coordinate.latitude
            && lhs.coordinate.longitude == rhs.coordinate.longitude
            && lhs.timestamp == rhs.timestamp
            && lhs.intendedSpeedMPS == rhs.intendedSpeedMPS
            && lhs.intendedCourseDegrees == rhs.intendedCourseDegrees
            && lhs.activity == rhs.activity
            && lhs.injectionSucceeded == rhs.injectionSucceeded
            && lhs.rpcLatencyMS == rhs.rpcLatencyMS
            && lhs.derivedStepMeters == rhs.derivedStepMeters
            && lhs.derivedDeltaSeconds == rhs.derivedDeltaSeconds
            && lhs.derivedSpeedMPS == rhs.derivedSpeedMPS
    }
}

public struct ObservedOSLocationSnapshot: Equatable, @unchecked Sendable {
    public let coordinate: CLLocationCoordinate2D
    public let horizontalAccuracy: Double
    public let speedMPS: Double       // < 0 when OS marks speed invalid (-1.0)
    public let courseDegrees: Double  // < 0 when OS marks course invalid (-1.0)
    public let timestamp: Date

    public var hasValidOSSpeed: Bool { speedMPS.isFinite && speedMPS >= 0 }
    public var hasValidOSCourse: Bool { courseDegrees.isFinite && courseDegrees >= 0 }
    public var speedMPH: Double? { hasValidOSSpeed ? (speedMPS * 2.236936) : nil }

    public static func == (lhs: ObservedOSLocationSnapshot, rhs: ObservedOSLocationSnapshot) -> Bool {
        lhs.coordinate.latitude == rhs.coordinate.latitude
            && lhs.coordinate.longitude == rhs.coordinate.longitude
            && lhs.horizontalAccuracy == rhs.horizontalAccuracy
            && lhs.speedMPS == rhs.speedMPS
            && lhs.courseDegrees == rhs.courseDegrees
            && lhs.timestamp == rhs.timestamp
    }
}

public struct MovementAuditReport: Equatable {
    public let scenarioName: String
    public let sampleCount: Int
    public let totalDisplacementMeters: Double
    public let elapsedDurationSeconds: Double
    public let minDerivedMPH: Double
    public let meanDerivedMPH: Double
    public let maxDerivedMPH: Double
    public let maxSingleStepMeters: Double
    public let nonMonotonicTimestampCount: Int
    public let invalidCoordinateCount: Int
    public let failedInjectionCount: Int
    public let discontinuityCount: Int
    public let passed: Bool
    public let failureReasons: [String]
}

/// Thread-safe runtime & test auditor that inspects every transmitted coordinate stream,
/// derives actual velocity from consecutive `(coordinate, timestamp)` emissions, and detects
/// discontinuities, timestamp regressions, stalled motion, or excess drift.
public final class LocationPipelineAuditor: @unchecked Sendable {
    private let lock = NSLock()
    private var samples: [EmittedLocationRecord] = []
    private var maxCapacity: Int
    private var latestOSObservation: ObservedOSLocationSnapshot?

    public init(maxCapacity: Int = 500) {
        self.maxCapacity = max(10, maxCapacity)
    }

    public func reset() {
        lock.lock()
        samples.removeAll()
        lock.unlock()
    }

    public func recordOSObservation(_ snapshot: ObservedOSLocationSnapshot) {
        lock.lock()
        latestOSObservation = snapshot
        lock.unlock()
    }

    public var currentOSObservation: ObservedOSLocationSnapshot? {
        lock.lock()
        defer { lock.unlock() }
        return latestOSObservation
    }

    @discardableResult
    public func recordTransmission(
        coordinate: CLLocationCoordinate2D,
        timestamp: Date,
        intendedSpeedMPS: Double,
        intendedCourseDegrees: Double,
        activity: MovementActivityKind,
        injectionSucceeded: Bool,
        rpcLatencyMS: Double = 0.0
    ) -> EmittedLocationRecord {
        lock.lock()
        defer { lock.unlock() }

        let prev = samples.last
        let seq = (prev?.sequenceIndex ?? -1) + 1
        let stepMeters: Double
        let dt: Double
        let derivedMPS: Double

        if let prev,
           RouteSimulationEngine.isValidCoordinate(prev.coordinate),
           RouteSimulationEngine.isValidCoordinate(coordinate) {
            stepMeters = RouteSimulationEngine.haversineDistance(from: prev.coordinate, to: coordinate)
            dt = timestamp.timeIntervalSince(prev.timestamp)
            derivedMPS = dt > 1e-4 ? (stepMeters / dt) : 0.0
        } else {
            stepMeters = 0.0
            dt = 0.0
            derivedMPS = 0.0
        }

        let entry = EmittedLocationRecord(
            id: UUID(),
            sequenceIndex: seq,
            coordinate: coordinate,
            timestamp: timestamp,
            intendedSpeedMPS: max(0.0, intendedSpeedMPS.isFinite ? intendedSpeedMPS : 0.0),
            intendedCourseDegrees: RouteSimulationEngine.normalizeBearing(intendedCourseDegrees),
            activity: activity,
            injectionSucceeded: injectionSucceeded,
            rpcLatencyMS: rpcLatencyMS.isFinite ? max(0.0, rpcLatencyMS) : 0.0,
            derivedStepMeters: stepMeters,
            derivedDeltaSeconds: dt,
            derivedSpeedMPS: derivedMPS
        )

        samples.append(entry)
        if samples.count > maxCapacity {
            samples.removeFirst(samples.count - maxCapacity)
        }
        return entry
    }

    public var allSamples: [EmittedLocationRecord] {
        lock.lock()
        defer { lock.unlock() }
        return samples
    }

    public var latestSample: EmittedLocationRecord? {
        lock.lock()
        defer { lock.unlock() }
        return samples.last
    }

    /// Evaluates recorded `(coordinate, timestamp)` emissions against strict physical continuity invariants.
    public func evaluate(
        scenarioName: String,
        expectedMinMeanMPH: Double = 0.0,
        expectedMaxMeanMPH: Double = 150.0,
        maxAllowedStepSpeedMPH: Double = 140.0,
        allowZeroMovement: Bool = false
    ) -> MovementAuditReport {
        let recorded = allSamples
        guard recorded.count >= 2 else {
            return MovementAuditReport(
                scenarioName: scenarioName,
                sampleCount: recorded.count,
                totalDisplacementMeters: 0,
                elapsedDurationSeconds: 0,
                minDerivedMPH: 0,
                meanDerivedMPH: 0,
                maxDerivedMPH: 0,
                maxSingleStepMeters: 0,
                nonMonotonicTimestampCount: 0,
                invalidCoordinateCount: recorded.filter { !RouteSimulationEngine.isValidCoordinate($0.coordinate) }.count,
                failedInjectionCount: recorded.filter { !$0.injectionSucceeded }.count,
                discontinuityCount: 0,
                passed: false,
                failureReasons: ["Insufficient samples (\(recorded.count)) to verify movement or continuity."]
            )
        }

        var invalidCoords = 0
        var failedInjections = 0
        var nonMonotonic = 0
        var discontinuities = 0
        var totalDistance = 0.0
        var minMPH = Double.infinity
        var maxMPH = 0.0
        var maxStep = 0.0

        for (idx, item) in recorded.enumerated() {
            if !RouteSimulationEngine.isValidCoordinate(item.coordinate) {
                invalidCoords += 1
            }
            if !item.injectionSucceeded {
                failedInjections += 1
            }
            if idx > 0 {
                if item.derivedDeltaSeconds <= 0.0 {
                    nonMonotonic += 1
                }
                totalDistance += item.derivedStepMeters
                maxStep = max(maxStep, item.derivedStepMeters)
                let mph = item.derivedSpeedMPH
                minMPH = min(minMPH, mph)
                maxMPH = max(maxMPH, mph)
                if item.derivedDeltaSeconds > 0.0 && mph > maxAllowedStepSpeedMPH {
                    discontinuities += 1
                }
            }
        }

        let totalDuration = recorded.last!.timestamp.timeIntervalSince(recorded.first!.timestamp)
        let meanMPH = totalDuration > 1e-4 ? ((totalDistance / totalDuration) * 2.236936) : 0.0
        let resolvedMinMPH = minMPH.isFinite ? minMPH : 0.0

        var failures: [String] = []
        if invalidCoords > 0 { failures.append("\(invalidCoords) invalid coordinate(s)") }
        if failedInjections > 0 { failures.append("\(failedInjections) failed OS transmission(s)") }
        if nonMonotonic > 0 { failures.append("\(nonMonotonic) non-monotonic timestamp delta(s)") }
        if totalDuration <= 0 { failures.append("Total elapsed duration <= 0s") }
        if discontinuities > 0 { failures.append("\(discontinuities) discontinuity jump(s) exceeding \(String(format: "%.1f", maxAllowedStepSpeedMPH)) mph") }
        if meanMPH < expectedMinMeanMPH {
            failures.append("Mean derived speed \(String(format: "%.2f", meanMPH)) mph < expected minimum \(String(format: "%.2f", expectedMinMeanMPH)) mph")
        }
        if meanMPH > expectedMaxMeanMPH {
            failures.append("Mean derived speed \(String(format: "%.2f", meanMPH)) mph > expected maximum \(String(format: "%.2f", expectedMaxMeanMPH)) mph")
        }
        if !allowZeroMovement && totalDistance < 1.0 {
            failures.append("Total displacement was \(String(format: "%.2f", totalDistance)) m (expected active movement)")
        }

        return MovementAuditReport(
            scenarioName: scenarioName,
            sampleCount: recorded.count,
            totalDisplacementMeters: totalDistance,
            elapsedDurationSeconds: max(0.0, totalDuration),
            minDerivedMPH: resolvedMinMPH,
            meanDerivedMPH: meanMPH,
            maxDerivedMPH: maxMPH,
            maxSingleStepMeters: maxStep,
            nonMonotonicTimestampCount: nonMonotonic,
            invalidCoordinateCount: invalidCoords,
            failedInjectionCount: failedInjections,
            discontinuityCount: discontinuities,
            passed: failures.isEmpty,
            failureReasons: failures
        )
    }
}

// MARK: - Deterministic Scenario Verification Suite

public enum MovementScenarioVerifier {
    /// Runs end-to-end stationary, walking, and driving simulations through the production
    /// `RouteSimulationEngine` & `RoutePlaybackState` into a `RecordingLocationSink` and audits
    /// the real emitted `(lat, lon, timestamp)` stream.
    public static func runAllScenarios(
        origin: CLLocationCoordinate2D = CLLocationCoordinate2D(latitude: 37.7749, longitude: -122.4194)
    ) -> [MovementAuditReport] {
        [
            runStationaryScenario(anchor: origin),
            runWalkingScenario(start: origin),
            runDrivingScenario(start: origin)
        ]
    }

    public static func runStationaryScenario(
        anchor: CLLocationCoordinate2D,
        tickCount: Int = 15,
        intervalSeconds: Double = 2.5
    ) -> MovementAuditReport {
        let sink = RecordingLocationSink()
        let auditor = LocationPipelineAuditor()
        let baseDate = Date(timeIntervalSince1970: 1_750_000_000)

        var driftEast = 0.0
        var driftNorth = 0.0
        let initialOk = sink.transmitCoordinate(latitude: anchor.latitude, longitude: anchor.longitude, at: baseDate)
        auditor.recordTransmission(
            coordinate: anchor,
            timestamp: baseDate,
            intendedSpeedMPS: 0.0,
            intendedCourseDegrees: 0.0,
            activity: .stationary,
            injectionSucceeded: initialOk
        )

        for i in 1...tickCount {
            let t = baseDate.addingTimeInterval(Double(i) * intervalSeconds)
            // Matches SpoofSession stationary micro-drift restorative spring (bounded <= ±0.25m)
            let stepE = sin(Double(i) * 1.7) * 0.05 - (driftEast * 0.30)
            let stepN = cos(Double(i) * 2.1) * 0.05 - (driftNorth * 0.30)
            driftEast = min(0.25, max(-0.25, driftEast + stepE))
            driftNorth = min(0.25, max(-0.25, driftNorth + stepN))
            let coord = RouteSimulationEngine.offsetCoordinate(anchor, eastMeters: driftEast, northMeters: driftNorth)

            let ok = sink.transmitCoordinate(latitude: coord.latitude, longitude: coord.longitude, at: t)
            auditor.recordTransmission(
                coordinate: coord,
                timestamp: t,
                intendedSpeedMPS: 0.0,
                intendedCourseDegrees: 0.0,
                activity: .stationary,
                injectionSucceeded: ok
            )
        }

        return auditor.evaluate(
            scenarioName: "Stationary Hold (Zero-Drift Guard)",
            expectedMinMeanMPH: 0.0,
            expectedMaxMeanMPH: 0.25,
            maxAllowedStepSpeedMPH: 0.6,
            allowZeroMovement: true
        )
    }

    public static func runWalkingScenario(
        start: CLLocationCoordinate2D,
        ticks: Int = 45,
        stepSeconds: Double = 1.0
    ) -> MovementAuditReport {
        let mid = RouteSimulationEngine.offsetCoordinate(start, eastMeters: 25, northMeters: 30)
        let end = RouteSimulationEngine.offsetCoordinate(mid, eastMeters: 30, northMeters: 0)
        let plan = RoutePlaybackPlan(coordinates: RouteBuilder.sample(coordinates: [start, mid, end], every: 5.0))
        var playback = RoutePlaybackState(plan: plan)

        let engine = RouteSimulationEngine(speedVarianceRangeMPH: 2.0)
        engine.reset(initialSpeedMPS: TravelMode.walk.baseSpeed, initialHeading: playback.currentHeadingDegrees)
        engine.enableRandomSpeedFluctuations = true
        engine.enableGPSJitter = true

        let sink = RecordingLocationSink()
        let auditor = LocationPipelineAuditor()
        let baseDate = Date(timeIntervalSince1970: 1_750_001_000)

        let startOk = sink.transmitCoordinate(latitude: start.latitude, longitude: start.longitude, at: baseDate)
        auditor.recordTransmission(
            coordinate: start,
            timestamp: baseDate,
            intendedSpeedMPS: TravelMode.walk.baseSpeed,
            intendedCourseDegrees: playback.currentHeadingDegrees,
            activity: .walking,
            injectionSucceeded: startOk
        )

        for i in 1...ticks {
            if playback.isFinished { break }
            let t = baseDate.addingTimeInterval(Double(i) * stepSeconds)
            let nextSpeed = engine.computeNextSpeed(
                baseSpeedMPS: TravelMode.walk.baseSpeed,
                travelMode: .walk,
                turnAngleDegrees: playback.upcomingTurnAngleDegrees,
                elapsedSeconds: stepSeconds
            )
            let step = playback.advance(byMeters: nextSpeed * stepSeconds)
            let telemetry = engine.generateTelemetryPayload(
                rawCoordinate: step.coordinate,
                headingDegrees: step.headingDegrees,
                speedMPS: nextSpeed,
                travelMode: .walk
            )

            let ok = sink.transmitCoordinate(
                latitude: telemetry.coordinate.latitude,
                longitude: telemetry.coordinate.longitude,
                at: t
            )
            auditor.recordTransmission(
                coordinate: telemetry.coordinate,
                timestamp: t,
                intendedSpeedMPS: telemetry.speedMPS,
                intendedCourseDegrees: telemetry.courseDegrees,
                activity: .walking,
                injectionSucceeded: ok
            )
        }

        return auditor.evaluate(
            scenarioName: "Walking Route (~1.6 mph)",
            expectedMinMeanMPH: 1.0,
            expectedMaxMeanMPH: 2.3,
            maxAllowedStepSpeedMPH: 3.5,
            allowZeroMovement: false
        )
    }

    public static func runDrivingScenario(
        start: CLLocationCoordinate2D,
        ticks: Int = 60,
        stepSeconds: Double = 1.0
    ) -> MovementAuditReport {
        let c1 = RouteSimulationEngine.offsetCoordinate(start, eastMeters: 0, northMeters: 600)
        let c2 = RouteSimulationEngine.offsetCoordinate(c1, eastMeters: 600, northMeters: 0)
        let plan = RoutePlaybackPlan(coordinates: RouteBuilder.sample(coordinates: [start, c1, c2], every: 12.0))
        var playback = RoutePlaybackState(plan: plan)

        let engine = RouteSimulationEngine(speedVarianceRangeMPH: 3.0)
        engine.reset(initialSpeedMPS: TravelMode.drive.baseSpeed, initialHeading: playback.currentHeadingDegrees)
        engine.enableRandomSpeedFluctuations = true
        engine.enableGPSJitter = true

        let sink = RecordingLocationSink()
        let auditor = LocationPipelineAuditor()
        let baseDate = Date(timeIntervalSince1970: 1_750_002_000)

        let startOk = sink.transmitCoordinate(latitude: start.latitude, longitude: start.longitude, at: baseDate)
        auditor.recordTransmission(
            coordinate: start,
            timestamp: baseDate,
            intendedSpeedMPS: TravelMode.drive.baseSpeed,
            intendedCourseDegrees: playback.currentHeadingDegrees,
            activity: .driving,
            injectionSucceeded: startOk
        )

        for i in 1...ticks {
            if playback.isFinished { break }
            let t = baseDate.addingTimeInterval(Double(i) * stepSeconds)
            let nextSpeed = engine.computeNextSpeed(
                baseSpeedMPS: TravelMode.drive.baseSpeed,
                travelMode: .drive,
                turnAngleDegrees: playback.upcomingTurnAngleDegrees,
                elapsedSeconds: stepSeconds
            )
            let step = playback.advance(byMeters: nextSpeed * stepSeconds)
            let telemetry = engine.generateTelemetryPayload(
                rawCoordinate: step.coordinate,
                headingDegrees: step.headingDegrees,
                speedMPS: nextSpeed,
                travelMode: .drive
            )

            let ok = sink.transmitCoordinate(
                latitude: telemetry.coordinate.latitude,
                longitude: telemetry.coordinate.longitude,
                at: t
            )
            auditor.recordTransmission(
                coordinate: telemetry.coordinate,
                timestamp: t,
                intendedSpeedMPS: telemetry.speedMPS,
                intendedCourseDegrees: telemetry.courseDegrees,
                activity: .driving,
                injectionSucceeded: ok
            )
        }

        return auditor.evaluate(
            scenarioName: "Driving Route (~35 mph w/ Cornering)",
            expectedMinMeanMPH: 18.0,
            expectedMaxMeanMPH: 43.0,
            maxAllowedStepSpeedMPH: 50.0,
            allowZeroMovement: false
        )
    }
}

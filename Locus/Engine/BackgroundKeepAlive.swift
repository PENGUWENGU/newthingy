import CoreLocation
import Foundation

final class BackgroundKeepAlive: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private let lock = NSLock()
    private var _lastKnownCoordinate: CLLocationCoordinate2D?
    private var _lastObservedSnapshot: ObservedOSLocationSnapshot?
    var onOSLocationUpdate: ((ObservedOSLocationSnapshot) -> Void)?

    var lastKnownCoordinate: CLLocationCoordinate2D? {
        lock.lock()
        defer { lock.unlock() }
        return _lastKnownCoordinate
    }

    var lastObservedSnapshot: ObservedOSLocationSnapshot? {
        lock.lock()
        defer { lock.unlock() }
        return _lastObservedSnapshot
    }

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        manager.distanceFilter = kCLDistanceFilterNone
        manager.activityType = .automotiveNavigation
        manager.pausesLocationUpdatesAutomatically = false
        manager.allowsBackgroundLocationUpdates = true
        manager.showsBackgroundLocationIndicator = false
    }

    func start() {
        manager.requestAlwaysAuthorization()
        manager.startUpdatingLocation()
    }

    func stop() {
        manager.stopUpdatingLocation()
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let latest = locations.last,
              latest.horizontalAccuracy >= 0,
              RouteSimulationEngine.isValidCoordinate(latest.coordinate) else { return }
        let snapshot = ObservedOSLocationSnapshot(
            coordinate: latest.coordinate,
            horizontalAccuracy: latest.horizontalAccuracy,
            speedMPS: latest.speed,
            courseDegrees: latest.course,
            timestamp: latest.timestamp
        )
        lock.lock()
        _lastKnownCoordinate = latest.coordinate
        _lastObservedSnapshot = snapshot
        let callback = onOSLocationUpdate
        lock.unlock()
        callback?(snapshot)
    }
}

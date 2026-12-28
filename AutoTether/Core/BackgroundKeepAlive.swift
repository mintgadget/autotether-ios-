import Foundation
import CoreLocation

/// Keeps the iOS app alive in the background while driving or parked with Wireless CarPlay
/// using continuous low-power location updates so iOS does not suspend the proxy socket.
final class BackgroundKeepAlive: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published var isEnabled = false
    @Published var authorizationStatus: CLAuthorizationStatus

    private let manager = CLLocationManager()

    override init() {
        self.authorizationStatus = manager.authorizationStatus
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
        manager.distanceFilter = kCLDistanceFilterNone
        manager.pausesLocationUpdatesAutomatically = false
        #if os(iOS)
        manager.showsBackgroundLocationIndicator = true
        #endif
    }

    func setEnabled(_ enabled: Bool) {
        isEnabled = enabled
        if enabled {
            if manager.authorizationStatus == .notDetermined {
                manager.requestAlwaysAuthorization()
            }
            manager.allowsBackgroundLocationUpdates = true
            manager.startUpdatingLocation()
        } else {
            manager.stopUpdatingLocation()
            manager.allowsBackgroundLocationUpdates = false
        }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        DispatchQueue.main.async {
            self.authorizationStatus = manager.authorizationStatus
        }
        if isEnabled && (manager.authorizationStatus == .authorizedAlways || manager.authorizationStatus == .authorizedWhenInUse) {
            manager.allowsBackgroundLocationUpdates = true
            manager.startUpdatingLocation()
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        // Intentionally unused; location callbacks exist solely to keep the proxy socket alive in background.
    }
}

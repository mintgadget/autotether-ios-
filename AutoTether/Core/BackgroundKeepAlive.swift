import Foundation
import CoreLocation

/// Keeps the iOS app alive in the background while driving with Wireless CarPlay
/// using ultra-low-power location updates (3 km accuracy) so it never interferes with CarPlay audio.
final class BackgroundKeepAlive: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published var isEnabled = false
    @Published var authorizationStatus: CLAuthorizationStatus

    private let manager = CLLocationManager()

    override init() {
        self.authorizationStatus = manager.authorizationStatus
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyThreeKilometers
        manager.distanceFilter = 500
        manager.pausesLocationUpdatesAutomatically = false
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

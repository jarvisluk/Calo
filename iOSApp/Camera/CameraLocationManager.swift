#if os(iOS)
import Foundation
import CoreLocation
import os
import GRFilmCore

@MainActor
public final class CameraLocationManager: NSObject {
    public var onStatusChange: ((_ statusDescription: String, _ isAuthorized: Bool) -> Void)?

    private let locationManager = CLLocationManager()
    private var isEnabled: Bool = true
    private var isCameraActive: Bool = false

    private struct SnapshotState: Sendable {
        var isEnabled: Bool = true
        var isAuthorized: Bool = false
        var latestLocation: PhotoLocationMetadata?
        var latestHeadingDegrees: Double?
        var latestHeadingIsTrueNorth: Bool = true
        var latestHeadingTimestamp: Date?
    }
    private nonisolated let stateLock = OSAllocatedUnfairLock(initialState: SnapshotState())

    public override init() {
        super.init()
        locationManager.delegate = self
        locationManager.desiredAccuracy = kCLLocationAccuracyBest
        locationManager.distanceFilter = 5.0
        locationManager.headingFilter = 5.0
        refreshAuthorizationSnapshot()
    }

    public var authorizationStatus: CLAuthorizationStatus {
        locationManager.authorizationStatus
    }

    public var isAuthorized: Bool {
        let status = locationManager.authorizationStatus
        return status == .authorizedWhenInUse || status == .authorizedAlways
    }

    public var statusDescription: String {
        if !isEnabled {
            return L10n.tr("loc.off")
        }
        switch locationManager.authorizationStatus {
        case .authorizedWhenInUse, .authorizedAlways:
            if let loc = stateLock.withLock({ $0.latestLocation }),
               abs(loc.timestamp.timeIntervalSinceNow) <= 900 {
                if let acc = loc.horizontalAccuracy {
                    return L10n.fmt("loc.active_acc_fmt", max(1.0, acc))
                }
                return L10n.tr("loc.active")
            }
            return L10n.tr("loc.locating")
        case .notDetermined:
            return L10n.tr("loc.not_determined")
        case .denied, .restricted:
            return L10n.tr("loc.denied")
        @unknown default:
            return L10n.tr("loc.unavailable")
        }
    }

    public func updateTracking(enabled: Bool, isCameraActive: Bool, requestPermissionIfNeeded: Bool = false) {
        self.isEnabled = enabled
        self.isCameraActive = isCameraActive
        stateLock.withLock { $0.isEnabled = enabled }

        guard enabled else {
            stopHardwareUpdates()
            notifyStatus()
            return
        }

        let status = locationManager.authorizationStatus
        switch status {
        case .notDetermined:
            if requestPermissionIfNeeded && isCameraActive {
                locationManager.requestWhenInUseAuthorization()
            }
        case .authorizedWhenInUse, .authorizedAlways:
            if isCameraActive {
                startHardwareUpdates()
            } else {
                stopHardwareUpdates()
            }
        case .denied, .restricted:
            stopHardwareUpdates()
        @unknown default:
            stopHardwareUpdates()
        }

        refreshAuthorizationSnapshot()
        notifyStatus()
    }

    public func requestWhenInUseAuthorizationDirectly() {
        isEnabled = true
        stateLock.withLock { $0.isEnabled = true }
        if locationManager.authorizationStatus == .notDetermined {
            locationManager.requestWhenInUseAuthorization()
        }
        refreshAuthorizationSnapshot()
        notifyStatus()
    }

    public nonisolated func currentLocationMetadata() -> PhotoLocationMetadata? {
        stateLock.withLock { state in
            guard state.isEnabled, state.isAuthorized, let loc = state.latestLocation else {
                return nil
            }
            guard abs(loc.timestamp.timeIntervalSinceNow) <= 900, loc.isValidCoordinate else {
                return nil
            }

            var heading: Double? = loc.headingDegrees
            var isTrue = loc.headingIsTrueNorth
            if let h = state.latestHeadingDegrees,
               let hTime = state.latestHeadingTimestamp,
               abs(hTime.timeIntervalSinceNow) <= 30 {
                heading = h
                isTrue = state.latestHeadingIsTrueNorth
            }

            return PhotoLocationMetadata(
                latitude: loc.latitude,
                longitude: loc.longitude,
                altitude: loc.altitude,
                horizontalAccuracy: loc.horizontalAccuracy,
                speedMetersPerSecond: loc.speedMetersPerSecond,
                headingDegrees: heading,
                headingIsTrueNorth: isTrue,
                timestamp: loc.timestamp
            )
        }
    }

    public nonisolated static func makeCLLocation(from meta: PhotoLocationMetadata) -> CLLocation {
        let coord = CLLocationCoordinate2D(latitude: meta.latitude, longitude: meta.longitude)
        let alt = meta.altitude ?? 0.0
        let hAcc = meta.horizontalAccuracy ?? 10.0
        let vAcc = meta.altitude != nil ? 10.0 : -1.0
        let course = meta.headingDegrees ?? -1.0
        let speed = meta.speedMetersPerSecond ?? -1.0
        return CLLocation(
            coordinate: coord,
            altitude: alt,
            horizontalAccuracy: hAcc,
            verticalAccuracy: vAcc,
            course: course,
            speed: speed,
            timestamp: meta.timestamp
        )
    }

    private func startHardwareUpdates() {
        locationManager.startUpdatingLocation()
        if CLLocationManager.headingAvailable() {
            locationManager.startUpdatingHeading()
        }
    }

    private func stopHardwareUpdates() {
        locationManager.stopUpdatingLocation()
        if CLLocationManager.headingAvailable() {
            locationManager.stopUpdatingHeading()
        }
    }

    private func refreshAuthorizationSnapshot() {
        let authorized = isAuthorized
        stateLock.withLock { $0.isAuthorized = authorized }
    }

    private func notifyStatus() {
        onStatusChange?(statusDescription, isAuthorized)
    }

    private func handleUpdatedLocationMetadata(_ metadata: PhotoLocationMetadata) {
        stateLock.withLock { $0.latestLocation = metadata }
        notifyStatus()
    }

    private func handleUpdatedHeading(degrees: Double, isTrueNorth: Bool, timestamp: Date) {
        stateLock.withLock { state in
            state.latestHeadingDegrees = degrees
            state.latestHeadingIsTrueNorth = isTrueNorth
            state.latestHeadingTimestamp = timestamp
        }
    }
}

extension CameraLocationManager: CLLocationManagerDelegate {
    public nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.updateTracking(
                enabled: self.isEnabled,
                isCameraActive: self.isCameraActive,
                requestPermissionIfNeeded: false
            )
        }
    }

    public nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let latest = locations.last,
              latest.horizontalAccuracy >= 0,
              abs(latest.timestamp.timeIntervalSinceNow) <= 300 else {
            return
        }

        let meta = PhotoLocationMetadata(
            latitude: latest.coordinate.latitude,
            longitude: latest.coordinate.longitude,
            altitude: latest.verticalAccuracy >= 0 ? latest.altitude : nil,
            horizontalAccuracy: latest.horizontalAccuracy,
            speedMetersPerSecond: latest.speed >= 0 ? latest.speed : nil,
            headingDegrees: latest.course >= 0 ? latest.course : nil,
            headingIsTrueNorth: true,
            timestamp: latest.timestamp
        )
        guard meta.isValidCoordinate else { return }

        stateLock.withLock { $0.latestLocation = meta }
        Task { @MainActor [weak self] in
            self?.handleUpdatedLocationMetadata(meta)
        }
    }

    public nonisolated func locationManager(_ manager: CLLocationManager, didUpdateHeading newHeading: CLHeading) {
        guard newHeading.headingAccuracy >= 0 else { return }
        let degrees: Double
        let isTrue: Bool
        if newHeading.trueHeading >= 0 {
            degrees = newHeading.trueHeading
            isTrue = true
        } else if newHeading.magneticHeading >= 0 {
            degrees = newHeading.magneticHeading
            isTrue = false
        } else {
            return
        }
        let ts = newHeading.timestamp
        stateLock.withLock { state in
            state.latestHeadingDegrees = degrees
            state.latestHeadingIsTrueNorth = isTrue
            state.latestHeadingTimestamp = ts
        }
        Task { @MainActor [weak self] in
            self?.handleUpdatedHeading(degrees: degrees, isTrueNorth: isTrue, timestamp: ts)
        }
    }

    public nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
    }
}
#endif

import CoreLocation
#if canImport(MapKit)
import MapKit
#endif

/// A place as a person would name it, at the level of a town.
struct PlaceName: Sendable, Equatable {
    var locality: String?
    var country: String?
    /// For instance "Cambridge, United Kingdom".
    var summary: String
}

enum LocationError: Error, Equatable, LocalizedError {
    case denied, restricted, unavailable, timedOut

    var errorDescription: String? {
        switch self {
        case .denied:
            "Location access is turned off for Talkative. The user can allow it in Settings, under Privacy & Security, Location Services."
        case .restricted:
            "Location access is restricted on this device."
        case .unavailable:
            "The device's location could not be determined."
        case .timedOut:
            "The device's location did not arrive in time."
        }
    }
}

/// Where the device is, from Core Location, and what the place is called.
enum DeviceLocation {
    /// How long to wait for a fix.
    static let patience: Duration = .seconds(20)
    /// How long to wait when the system is asking the user for permission, as it does the first time.
    static let promptPatience: Duration = .seconds(90)

    /// The device's current location. The system asks the user for permission the first time.
    @MainActor
    static func current() async throws -> CLLocation {
        let asking = CLLocationManager().authorizationStatus == .notDetermined
        return try await withThrowingTaskGroup(of: CLLocation.self) { group in
            group.addTask { try await firstFix() }
            group.addTask {
                try await Task.sleep(for: asking ? promptPatience : patience)
                throw LocationError.timedOut
            }
            defer { group.cancelAll() }
            guard let first = try await group.next() else { throw LocationError.unavailable }
            return first
        }
    }

    private static func firstFix() async throws -> CLLocation {
        do {
            for try await update in CLLocationUpdate.liveUpdates() {
                if let location = update.location { return location }
                if update.authorizationDenied || update.authorizationDeniedGlobally { throw LocationError.denied }
                if update.authorizationRestricted { throw LocationError.restricted }
                // Otherwise the system is still asking the user, or has no fix yet: wait on.
            }
        } catch let error as LocationError {
            throw error
        } catch {
            throw LocationError.unavailable
        }
        throw LocationError.unavailable
    }

    /// What the place at `location` is called, to the town, from Apple's geocoder. Nil if it
    /// cannot say, or on systems before version 26, which have only the geocoder that replaced.
    @MainActor
    static func name(_ location: CLLocation) async -> PlaceName? {
        #if canImport(MapKit)
        if #available(iOS 26.0, macOS 26.0, tvOS 26.0, watchOS 26.0, visionOS 26.0, *) {
            guard let request = MKReverseGeocodingRequest(location: location),
                  let item = try? await request.mapItems.first,
                  let address = item.addressRepresentations else { return nil }
            let locality = address.cityName
            let country = address.regionName
            let summary = address.cityWithContext ?? [locality, country].compactMap { $0 }.joined(separator: ", ")
            guard !summary.isEmpty else { return nil }
            return PlaceName(locality: locality, country: country, summary: summary)
        }
        #endif
        return nil
    }
}

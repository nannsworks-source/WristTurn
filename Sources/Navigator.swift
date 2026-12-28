import Foundation
import Combine
import CoreLocation
import MapKit

struct Destination: Identifiable {
    let id = UUID()
    let name: String
    let detail: String
    let coordinate: CLLocationCoordinate2D
}

/// Holds the app's state. Everything here runs on the main thread.
final class Navigator: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published var results: [Destination] = []
    @Published var selected: Destination?
    @Published var mode: TravelMode = .car
    @Published var message: String?
    @Published private(set) var busy = false
    @Published private(set) var isNavigating = false
    @Published private(set) var isDemo = false
    @Published private(set) var headline = ""
    @Published private(set) var road = ""
    @Published private(set) var remaining = ""
    @Published private(set) var routePoints: [CLLocationCoordinate2D] = []

    private let manager = CLLocationManager()
    private var lastFix: CLLocation?
    private var route: NavRoute?
    private var target: Destination?
    private var activeMode: TravelMode = .car
    private var along = 0.0
    private var furthest = 0.0
    private var nextIndex = 0
    private var alerted: Set<Double> = []
    private var strayCount = 0
    private var lastReroute = Date.distantPast
    private var routedFrom: CLLocationCoordinate2D?
    private var session = UUID()
    private var demoTimer: Timer?
    private var demoDistance = 0.0

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyNearestTenMeters
        manager.distanceFilter = kCLDistanceFilterNone
        manager.pausesLocationUpdatesAutomatically = false
    }

    func activate() {
        BandNotifier.shared.requestPermission { [weak self] allowed in
            if !allowed {
                self?.message = "Notifications are off, so nothing can reach the band. Turn them on in Settings > WristTurn."
            }
        }
        if manager.authorizationStatus == .notDetermined {
            manager.requestWhenInUseAuthorization()
        }
    }

    // MARK: - Choosing a destination

    func submit(_ text: String) {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty, !busy else { return }
        if LinkParser.looksLikeLinkOrCoordinate(query) {
            importText(query)
        } else {
            find(query, near: lastFix?.coordinate, pickFirst: false)
        }
    }

    func importText(_ text: String) {
        guard !busy else { return }
        busy = true
        message = "Reading link…"
        Task { @MainActor in
            let result = await LinkParser.resolve(text)
            self.busy = false
            switch result {
            case .coordinate(let point, let name)?:
                let detail = String(format: "%.5f, %.5f", point.latitude, point.longitude)
                let place = Destination(name: name, detail: detail, coordinate: point)
                self.results = [place]
                self.selected = place
                self.message = "Check the pin on the map before you start."
            case .search(let query, let near)?:
                self.find(query, near: near ?? self.lastFix?.coordinate, pickFirst: true)
            case nil:
                self.message = "Couldn't read that link. Type the place name and search instead."
            }
        }
    }

    private func find(_ query: String, near: CLLocationCoordinate2D?, pickFirst: Bool) {
        busy = true
        message = "Searching…"
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = query
        if let near = near {
            request.region = MKCoordinateRegion(center: near, latitudinalMeters: 50_000, longitudinalMeters: 50_000)
        }
        MKLocalSearch(request: request).start { [weak self] response, _ in
            DispatchQueue.main.async {
                guard let self = self else { return }
                let items = response?.mapItems ?? []
                let found: [Destination] = items.prefix(6).map { item in
                    Destination(name: item.name ?? query,
                                detail: item.placemark.title ?? "",
                                coordinate: item.placemark.coordinate)
                }
                self.busy = false
                self.results = found
                self.selected = (pickFirst || found.count == 1) ? found.first : nil
                if found.isEmpty {
                    self.message = "Nothing found for \"\(query)\"."
                } else {
                    self.message = pickFirst ? "Check the pin on the map before you start." : nil
                }
            }
        }
    }

    // MARK: - Guidance

    func start(demo: Bool) {
        guard !busy, !isNavigating, let place = selected else { return }
        let status = manager.authorizationStatus
        guard status == .authorizedWhenInUse || status == .authorizedAlways else {
            message = "Allow location for WristTurn in Settings, then try again."
            manager.requestWhenInUseAuthorization()
            return
        }
        guard let fix = lastFix, fix.timestamp.timeIntervalSinceNow > -60, fix.horizontalAccuracy <= 100 else {
            message = "Still waiting for GPS. Go near a window or outdoors and try again."
            manager.startUpdatingLocation()
            return
        }

        busy = true
        message = "Finding a route…"
        let token = UUID()
        session = token
        let travel = mode
        Task { @MainActor in
            do {
                let found = try await Router.fetch(from: fix.coordinate, to: place.coordinate, mode: travel)
                guard self.session == token else { return }
                self.busy = false
                self.begin(found, to: place, mode: travel, demo: demo)
            } catch {
                guard self.session == token else { return }
                self.busy = false
                self.message = error.localizedDescription
            }
        }
    }

    func stop() {
        session = UUID()
        demoTimer?.invalidate()
        demoTimer = nil
        isNavigating = false
        isDemo = false
        busy = false
        route = nil
        target = nil
        routePoints = []
        headline = ""
        road = ""
        remaining = ""
        message = nil
        manager.allowsBackgroundLocationUpdates = false
        manager.desiredAccuracy = kCLLocationAccuracyNearestTenMeters
    }

    private func begin(_ newRoute: NavRoute, to place: Destination, mode travel: TravelMode, demo: Bool) {
        target = place
        activeMode = travel
        isNavigating = true
        isDemo = demo
        lastReroute = Date.distantPast
        routedFrom = lastFix?.coordinate
        message = demo ? "Demo ride running. Lock the iPhone to see the alerts on the band." : nil

        manager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        manager.activityType = travel == .car ? .automotiveNavigation : .otherNavigation
        // Setting this without the background mode in Info.plist would crash the app.
        let modes = Bundle.main.object(forInfoDictionaryKey: "UIBackgroundModes") as? [String] ?? []
        if modes.contains("location") {
            manager.allowsBackgroundLocationUpdates = true
            manager.showsBackgroundLocationIndicator = true
        }
        manager.startUpdatingLocation()

        install(newRoute, rerouted: false)
        if demo { startDemo() }
    }

    private func install(_ newRoute: NavRoute, rerouted: Bool) {
        route = newRoute
        routePoints = newRoute.points
        along = 0
        furthest = 0
        nextIndex = 0
        strayCount = 0
        announce(prefix: rerouted ? "New route. " : "")
    }

    private func startDemo() {
        demoDistance = 0
        demoTimer?.invalidate()
        demoTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            guard let self = self, let current = self.route else { return }
            self.demoDistance += self.activeMode.demoSpeed
            if let position = current.coordinate(at: self.demoDistance) {
                self.process(position)
            }
        }
    }

    private func process(_ position: CLLocationCoordinate2D) {
        guard isNavigating, let current = route else { return }
        let match = current.match(position, near: along, limit: activeMode.offRouteLimit)
        // Going back the way you came is on the route line but still wrong.
        let goingBack = furthest - match.along > 150
        if match.offset > activeMode.offRouteLimit || goingBack {
            strayCount += 1
            if strayCount >= 4 { reroute(from: position) }
            return
        }
        if strayCount > 0 && !isDemo { message = nil }
        strayCount = 0
        along = match.along
        furthest = max(furthest, along)

        if current.length - along <= activeMode.arrivalRadius {
            arrive()
            return
        }

        var passed = false
        while nextIndex < current.maneuvers.count - 1, along > current.maneuvers[nextIndex].along + 10 {
            nextIndex += 1
            passed = true
        }
        if passed {
            announce(prefix: "")
            return
        }

        refreshTexts()
        guard let distance = distanceToTurn() else { return }
        let due = activeMode.alertDistances.filter { distance <= $0 && !alerted.contains($0) }
        if !due.isEmpty {
            alerted.formUnion(due)
            sendAlert(prefix: "")
        }
    }

    private func reroute(from position: CLLocationCoordinate2D) {
        guard !isDemo, let place = target, Date().timeIntervalSince(lastReroute) > 20 else { return }
        if let origin = routedFrom, Geo.metres(origin, position) < 60 { return }
        routedFrom = position
        lastReroute = Date()
        message = "Off route. Finding a new one…"
        let token = session
        let travel = activeMode
        Task { @MainActor in
            do {
                let found = try await Router.fetch(from: position, to: place.coordinate, mode: travel)
                guard self.session == token, self.isNavigating else { return }
                self.message = nil
                self.install(found, rerouted: true)
            } catch {
                guard self.session == token, self.isNavigating else { return }
                self.message = "Couldn't find a new route yet. Trying again shortly."
            }
        }
    }

    private func arrive() {
        let name = target?.name ?? ""
        stop()
        message = "You have arrived."
        BandNotifier.shared.send(title: "ARRIVED", body: name.isEmpty ? "You are at your destination" : name)
    }

    /// First alert for the turn now coming up.
    private func announce(prefix: String) {
        guard let distance = distanceToTurn() else { return }
        // Distances we are already close to, or past, must not buzz a second time.
        alerted = Set(activeMode.alertDistances.filter { $0 >= distance * 0.6 })
        refreshTexts()
        sendAlert(prefix: prefix)
    }

    private func distanceToTurn() -> Double? {
        guard let current = route, current.maneuvers.indices.contains(nextIndex) else { return nil }
        return max(0, current.maneuvers[nextIndex].along - along)
    }

    private func refreshTexts() {
        guard let current = route, let distance = distanceToTurn() else { return }
        let turn = current.maneuvers[nextIndex]
        let arrows = UserDefaults.standard.object(forKey: "arrows") as? Bool ?? true
        headline = [arrows ? turn.arrow : "", turn.action, Navigator.format(distance)]
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        road = turn.road
        remaining = Navigator.format(max(0, current.length - along)) + " left"
    }

    private func sendAlert(prefix: String) {
        let details = [road, remaining].filter { !$0.isEmpty }.joined(separator: " · ")
        BandNotifier.shared.send(title: headline, body: prefix + details)
    }

    static func format(_ metres: Double) -> String {
        if metres < 20 { return "NOW" }
        if metres < 100 { return "\(Int((metres / 5).rounded()) * 5) m" }
        if metres < 995 { return "\(Int((metres / 10).rounded()) * 10) m" }
        return String(format: "%.1f km", metres / 1000)
    }

    // MARK: - CLLocationManagerDelegate

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        switch manager.authorizationStatus {
        case .authorizedWhenInUse, .authorizedAlways:
            manager.startUpdatingLocation()
            if manager.accuracyAuthorization == .reducedAccuracy {
                message = "Turn on Precise Location in Settings > WristTurn > Location."
            }
        case .denied, .restricted:
            stop()
            message = "Location is off. Allow it in Settings > WristTurn > Location."
        default:
            break
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let fix = locations.last, fix.horizontalAccuracy >= 0 else { return }
        lastFix = fix
        guard isNavigating, !isDemo,
              fix.horizontalAccuracy <= 65,
              fix.timestamp.timeIntervalSinceNow > -10 else { return }
        process(fix.coordinate)
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        // Short GPS dropouts recover by themselves. Permission changes arrive above.
    }
}

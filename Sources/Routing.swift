import Foundation
import CoreLocation

enum TravelMode: String, CaseIterable, Identifiable {
    case car, bike, walk

    var id: String { rawValue }

    var label: String {
        switch self {
        case .car: return "Car"
        case .bike: return "Bicycle"
        case .walk: return "Walk"
        }
    }

    var server: String {
        switch self {
        case .car: return "routed-car"
        case .bike: return "routed-bike"
        case .walk: return "routed-foot"
        }
    }

    /// Metres before a turn at which the band is alerted again.
    var alertDistances: [Double] {
        switch self {
        case .car: return [500, 200, 60]
        case .bike: return [200, 50]
        case .walk: return [100, 30]
        }
    }

    var offRouteLimit: Double {
        switch self {
        case .car: return 50
        case .bike: return 40
        case .walk: return 35
        }
    }

    var arrivalRadius: Double {
        switch self {
        case .car: return 35
        case .bike: return 25
        case .walk: return 20
        }
    }

    /// Speed of the demo ride, metres per second.
    var demoSpeed: Double {
        switch self {
        case .car: return 14
        case .bike: return 7
        case .walk: return 4
        }
    }
}

struct Maneuver {
    let arrow: String
    let action: String
    let road: String
    /// Metres from the start of the route.
    let along: Double
}

enum Geo {
    static func metres(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double {
        CLLocation(latitude: a.latitude, longitude: a.longitude)
            .distance(from: CLLocation(latitude: b.latitude, longitude: b.longitude))
    }

    /// Distance from `p` to the segment a-b, and how far along it (0...1) the closest point is.
    static func project(_ p: CLLocationCoordinate2D,
                        onto a: CLLocationCoordinate2D,
                        _ b: CLLocationCoordinate2D) -> (distance: Double, t: Double) {
        let perLat = 111_320.0
        let perLon = 111_320.0 * cos(p.latitude * Double.pi / 180)
        let ax = (a.longitude - p.longitude) * perLon
        let ay = (a.latitude - p.latitude) * perLat
        let dx = (b.longitude - p.longitude) * perLon - ax
        let dy = (b.latitude - p.latitude) * perLat - ay
        let lengthSquared = dx * dx + dy * dy
        let t = lengthSquared > 0 ? min(1.0, max(0.0, -(ax * dx + ay * dy) / lengthSquared)) : 0.0
        let x = ax + t * dx
        let y = ay + t * dy
        return ((x * x + y * y).squareRoot(), t)
    }
}

struct NavRoute {
    let points: [CLLocationCoordinate2D]
    let cumulative: [Double]
    let maneuvers: [Maneuver]

    var length: Double { cumulative.last ?? 0 }

    /// Snaps a GPS position onto the route. It looks near the last known progress first,
    /// so roads the route uses twice don't cause jumps.
    func match(_ position: CLLocationCoordinate2D, near last: Double, limit: Double) -> (along: Double, offset: Double) {
        let local = closest(to: position, near: last, windowed: true)
        if let local = local, local.offset <= limit { return local }
        if let anywhere = closest(to: position, near: last, windowed: false), anywhere.offset <= limit {
            return anywhere
        }
        return local ?? (along: last, offset: Double.greatestFiniteMagnitude)
    }

    private func closest(to position: CLLocationCoordinate2D,
                         near last: Double,
                         windowed: Bool) -> (along: Double, offset: Double)? {
        guard points.count > 1 else { return nil }
        var best: (along: Double, offset: Double)?
        var bestScore = Double.greatestFiniteMagnitude
        for i in 0..<(points.count - 1) {
            if windowed && (cumulative[i + 1] < last - 60 || cumulative[i] > last + 600) { continue }
            let hit = Geo.project(position, onto: points[i], points[i + 1])
            let along = cumulative[i] + hit.t * (cumulative[i + 1] - cumulative[i])
            let score = hit.distance + max(0, along - last - 100) * 0.05 + max(0, last - along) * 0.05
            if score < bestScore {
                bestScore = score
                best = (along: along, offset: hit.distance)
            }
        }
        return best
    }

    func coordinate(at distance: Double) -> CLLocationCoordinate2D? {
        guard let first = points.first, let lastPoint = points.last else { return nil }
        if distance <= 0 { return first }
        guard let end = cumulative.firstIndex(where: { $0 >= distance }), end > 0 else { return lastPoint }
        let span = cumulative[end] - cumulative[end - 1]
        let t = span > 0 ? (distance - cumulative[end - 1]) / span : 0
        let a = points[end - 1]
        let b = points[end]
        return CLLocationCoordinate2D(latitude: a.latitude + (b.latitude - a.latitude) * t,
                                      longitude: a.longitude + (b.longitude - a.longitude) * t)
    }
}

enum RouteError: LocalizedError {
    case server
    case noRoute

    var errorDescription: String? {
        switch self {
        case .server: return "The route server didn't answer. Try again in a moment."
        case .noRoute: return "No route found for this way of travelling."
        }
    }
}

private struct OSRMResponse: Decodable {
    struct Route: Decodable { let legs: [Leg] }
    struct Leg: Decodable { let steps: [Step] }
    struct Step: Decodable {
        let name: String
        let ref: String?
        let geometry: Geometry
        let maneuver: Turn
    }
    struct Geometry: Decodable { let coordinates: [[Double]] }
    struct Turn: Decodable {
        let type: String
        let modifier: String?
        let exit: Int?
    }

    let code: String
    let routes: [Route]?
}

/// Routes from the public OSRM server run by FOSSGIS (OpenStreetMap data). No API key.
enum Router {
    static func fetch(from start: CLLocationCoordinate2D,
                      to end: CLLocationCoordinate2D,
                      mode: TravelMode) async throws -> NavRoute {
        let path = String(format: "%.6f,%.6f;%.6f,%.6f",
                          start.longitude, start.latitude, end.longitude, end.latitude)
        let address = "https://routing.openstreetmap.de/\(mode.server)/route/v1/driving/\(path)"
            + "?overview=false&steps=true&geometries=geojson"
        guard let url = URL(string: address) else { throw RouteError.server }

        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.setValue("WristTurn/1.0 (personal iOS app)", forHTTPHeaderField: "User-Agent")
        let (data, _) = try await URLSession.shared.data(for: request)

        guard let reply = try? JSONDecoder().decode(OSRMResponse.self, from: data) else {
            throw RouteError.server
        }
        guard reply.code == "Ok", let first = reply.routes?.first, let route = build(first) else {
            throw RouteError.noRoute
        }
        return route
    }

    private static func build(_ source: OSRMResponse.Route) -> NavRoute? {
        var points: [CLLocationCoordinate2D] = []
        var cumulative: [Double] = []
        var maneuvers: [Maneuver] = []

        for step in source.legs.flatMap({ $0.steps }) {
            // A step's turn happens where its geometry begins: the end of what we have so far.
            let turnAt = cumulative.last ?? 0
            for pair in step.geometry.coordinates where pair.count >= 2 {
                let point = CLLocationCoordinate2D(latitude: pair[1], longitude: pair[0])
                if let previous = points.last {
                    let gap = Geo.metres(previous, point)
                    if gap < 0.5 { continue }
                    cumulative.append((cumulative.last ?? 0) + gap)
                } else {
                    cumulative.append(0)
                }
                points.append(point)
            }
            if let maneuver = describe(step, at: turnAt) {
                maneuvers.append(maneuver)
            }
        }

        guard points.count > 1, !maneuvers.isEmpty else { return nil }
        return NavRoute(points: points, cumulative: cumulative, maneuvers: maneuvers)
    }

    private static func describe(_ step: OSRMResponse.Step, at along: Double) -> Maneuver? {
        let type = step.maneuver.type
        let modifier = step.maneuver.modifier ?? ""
        let side = modifier.contains("left") ? "LEFT" : (modifier.contains("right") ? "RIGHT" : "")
        let road = step.name.isEmpty ? (step.ref ?? "") : step.name

        func turn(_ action: String, _ text: String, arrow: String? = nil) -> Maneuver {
            Maneuver(arrow: arrow ?? Router.arrowFor(modifier), action: action, road: text, along: along)
        }

        switch type {
        case "depart", "exit roundabout", "exit rotary", "notification":
            return nil
        case "arrive":
            let text = side.isEmpty ? "Destination ahead" : "Destination on the \(side.lowercased())"
            return turn("ARRIVE", text, arrow: "●")
        case "roundabout", "rotary":
            let exit = step.maneuver.exit.map { "EXIT \($0)" } ?? "ROUNDABOUT"
            return turn(exit, road.isEmpty ? "At the roundabout" : "Roundabout, \(road)", arrow: "○")
        case "fork":
            return turn(side.isEmpty ? "AHEAD" : "KEEP \(side)", road)
        case "on ramp":
            return turn(side.isEmpty ? "RAMP" : "RAMP \(side)", road)
        case "off ramp":
            return turn(side.isEmpty ? "EXIT" : "EXIT \(side)", road)
        case "merge":
            return turn(side.isEmpty ? "MERGE" : "MERGE \(side)", road)
        default:
            if modifier.isEmpty || modifier == "straight" { return nil }
            return turn(modifier == "uturn" ? "U-TURN" : modifier.uppercased(), road)
        }
    }

    private static func arrowFor(_ modifier: String) -> String {
        switch modifier {
        case "left", "sharp left": return "←"
        case "right", "sharp right": return "→"
        case "slight left": return "↖"
        case "slight right": return "↗"
        case "uturn": return "↓"
        default: return "↑"
        }
    }
}

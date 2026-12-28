import Foundation
import CoreLocation

enum LinkResult {
    case coordinate(CLLocationCoordinate2D, String)
    case search(String, CLLocationCoordinate2D?)
}

/// Turns a Google Maps or Waze share link into a destination.
enum LinkParser {
    static func looksLikeLinkOrCoordinate(_ text: String) -> Bool {
        coordinate(text) != nil
            || text.contains("http")
            || text.contains("waze.com")
            || text.contains("goo.gl")
            || text.contains("google.com/maps")
    }

    static func resolve(_ text: String) async -> LinkResult? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return nil }
        if let point = coordinate(trimmed) { return .coordinate(point, "Dropped pin") }
        guard let url = firstURL(in: trimmed) else {
            return trimmed.count <= 200 ? .search(trimmed, nil) : nil
        }

        let host = url.host?.lowercased() ?? ""
        let short = host == "maps.app.goo.gl" || host == "goo.gl"
        if isWaze(host), let result = waze(url) { return result }
        if isGoogle(host), let result = google(url) { return result }
        guard short || isWaze(host) || isGoogle(host) else { return nil }

        // Short links have to be opened once to learn where they lead.
        guard let opened = await expand(url) else { return nil }
        let finalHost = opened.url.host?.lowercased() ?? ""
        if isWaze(finalHost), let result = waze(opened.url) { return result }
        if isGoogle(finalHost), let result = google(opened.url) { return result }
        if let point = pin(in: opened.page) { return .coordinate(point, "Shared place") }
        return nil
    }

    static func coordinate(_ text: String) -> CLLocationCoordinate2D? {
        let parts = text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard parts.count == 2, let lat = Double(parts[0]), let lon = Double(parts[1]) else { return nil }
        return valid(lat, lon)
    }

    // MARK: - Providers

    private static func isWaze(_ host: String) -> Bool {
        host == "waze.com" || host.hasSuffix(".waze.com")
    }

    private static func isGoogle(_ host: String) -> Bool {
        host.hasPrefix("maps.google.") || host.hasPrefix("www.google.")
            || host.hasPrefix("google.") || host.hasPrefix("consent.google.")
    }

    private static func waze(_ url: URL) -> LinkResult? {
        let query = queryItems(url)
        for key in ["ll", "latlng", "to"] {
            if var value = query[key] {
                if value.hasPrefix("ll.") { value.removeFirst(3) }
                if let point = coordinate(value) { return .coordinate(point, "Waze destination") }
            }
        }
        if let text = query["q"], !text.isEmpty { return .search(text, nil) }
        // Short share links look like waze.com/ul/h<geohash>.
        let segments = pathSegments(url)
        if segments.contains("ul"), let last = segments.last, last.hasPrefix("h"),
           let point = geohash(String(last.dropFirst())) {
            return .coordinate(point, "Waze destination")
        }
        return nil
    }

    private static func google(_ url: URL) -> LinkResult? {
        let query = queryItems(url)
        if url.host?.hasPrefix("consent.") == true {
            guard let next = query["continue"], let nextURL = URL(string: next),
                  nextURL.host?.hasPrefix("consent.") != true else { return nil }
            return google(nextURL)
        }

        let full = url.absoluteString.removingPercentEncoding ?? url.absoluteString
        let segments = pathSegments(url)

        var viewport: CLLocationCoordinate2D?
        if let at = segments.first(where: { $0.hasPrefix("@") }) {
            viewport = coordinate(at.dropFirst().split(separator: ",").prefix(2).joined(separator: ","))
        }
        var placeName: String?
        if let i = segments.firstIndex(of: "place"), i + 1 < segments.count, !segments[i + 1].hasPrefix("@") {
            placeName = segments[i + 1]
        }

        // Directions links: the destination is the last stop.
        if segments.contains("dir") {
            if let value = query["destination"] ?? query["daddr"], !value.isEmpty {
                return target(value, near: viewport)
            }
            if let point = lastPoint(in: full, pattern: "!1d(-?[0-9.]+)!2d(-?[0-9.]+)", latitudeFirst: false) {
                return .coordinate(point, "Shared destination")
            }
            let stops = segments.drop(while: { $0 != "dir" }).dropFirst()
                .filter { !$0.hasPrefix("@") && !$0.hasPrefix("data=") }
            if let last = stops.last { return target(last, near: viewport) }
        }

        if let point = pin(in: full) { return .coordinate(point, placeName ?? "Shared place") }
        for key in ["destination", "daddr", "query", "q", "ll"] {
            if let value = query[key], !value.isEmpty { return target(value, near: viewport) }
        }
        if let name = placeName { return target(name, near: viewport) }
        if let i = segments.firstIndex(of: "search"), i + 1 < segments.count {
            return target(segments[i + 1], near: viewport)
        }
        if let point = viewport { return .coordinate(point, "Shared map point") }
        return nil
    }

    private static func target(_ value: String, near: CLLocationCoordinate2D?) -> LinkResult {
        if let point = coordinate(value) { return .coordinate(point, "Shared place") }
        return .search(value, near)
    }

    // MARK: - Helpers

    private static func firstURL(in text: String) -> URL? {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else {
            return nil
        }
        let range = NSRange(text.startIndex..., in: text)
        let found = detector.matches(in: text, options: [], range: range)
            .compactMap { $0.url }
            .first(where: { $0.scheme == "http" || $0.scheme == "https" })
        guard let url = found, var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return nil
        }
        parts.scheme = "https"
        return parts.url
    }

    private static func queryItems(_ url: URL) -> [String: String] {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return [:] }
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%20")
        var result: [String: String] = [:]
        for item in parts.queryItems ?? [] {
            result[item.name] = item.value ?? ""
        }
        return result
    }

    private static func pathSegments(_ url: URL) -> [String] {
        let path = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedPath ?? url.path
        return path.split(separator: "/").map { part -> String in
            let spaced = part.replacingOccurrences(of: "+", with: " ")
            return spaced.removingPercentEncoding ?? spaced
        }
    }

    private static func pin(in text: String) -> CLLocationCoordinate2D? {
        lastPoint(in: text, pattern: "!3d(-?[0-9.]+)!4d(-?[0-9.]+)", latitudeFirst: true)
    }

    private static func lastPoint(in text: String, pattern: String, latitudeFirst: Bool) -> CLLocationCoordinate2D? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.matches(in: text, options: [], range: NSRange(text.startIndex..., in: text)).last,
              let firstRange = Range(match.range(at: 1), in: text),
              let secondRange = Range(match.range(at: 2), in: text),
              let a = Double(text[firstRange]),
              let b = Double(text[secondRange]) else { return nil }
        return latitudeFirst ? valid(a, b) : valid(b, a)
    }

    private static func valid(_ lat: Double, _ lon: Double) -> CLLocationCoordinate2D? {
        guard abs(lat) <= 90, abs(lon) <= 180, !(lat == 0 && lon == 0) else { return nil }
        return CLLocationCoordinate2D(latitude: lat, longitude: lon)
    }

    private static func geohash(_ code: String) -> CLLocationCoordinate2D? {
        let alphabet = Array("0123456789bcdefghjkmnpqrstuvwxyz")
        guard code.count >= 6, code.count <= 12 else { return nil }
        var lat = (low: -90.0, high: 90.0)
        var lon = (low: -180.0, high: 180.0)
        var isLongitude = true
        for character in code.lowercased() {
            guard let value = alphabet.firstIndex(of: character) else { return nil }
            for bit in stride(from: 4, through: 0, by: -1) {
                let upper = (value >> bit) & 1 == 1
                if isLongitude {
                    let mid = (lon.low + lon.high) / 2
                    if upper { lon.low = mid } else { lon.high = mid }
                } else {
                    let mid = (lat.low + lat.high) / 2
                    if upper { lat.low = mid } else { lat.high = mid }
                }
                isLongitude.toggle()
            }
        }
        return valid((lat.low + lat.high) / 2, (lon.low + lon.high) / 2)
    }

    private static func expand(_ url: URL) async -> (url: URL, page: String)? {
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        guard let reply = try? await URLSession.shared.data(for: request) else { return nil }
        let page = String(decoding: reply.0.prefix(2_000_000), as: UTF8.self)
        return (url: reply.1.url ?? url, page: page)
    }
}

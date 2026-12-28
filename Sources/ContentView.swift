import SwiftUI
import MapKit
import UIKit

struct ContentView: View {
    @StateObject private var nav = Navigator()
    @AppStorage("arrows") private var arrows = true
    @State private var query = ""
    @Environment(\.openURL) private var openURL

    var body: some View {
        NavigationStack {
            List {
                if let message = nav.message {
                    Section { Text(message) }
                }
                if nav.isNavigating {
                    guidance
                } else {
                    finder
                    if let place = nav.selected {
                        trip(to: place)
                    }
                }
                band
                music
                Section {
                    Text("Routes: © OpenStreetMap contributors, OSRM server by FOSSGIS. No live traffic.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("WristTurn")
        }
        .onAppear { nav.activate() }
    }

    private var guidance: some View {
        Section("Next turn") {
            Text(nav.headline).font(.title.bold())
            if !nav.road.isEmpty {
                Text(nav.road)
            }
            Text(nav.remaining).foregroundStyle(.secondary)
            Map(initialPosition: nav.isDemo ? MapCameraPosition.automatic
                                            : MapCameraPosition.userLocation(fallback: .automatic)) {
                UserAnnotation()
                MapPolyline(coordinates: nav.routePoints)
                    .stroke(.blue, lineWidth: 6)
            }
            .frame(height: 260)
            Button("Stop", role: .destructive) { nav.stop() }
        }
    }

    private var finder: some View {
        Section("Where to?") {
            TextField("Place, address or lat,lng", text: $query)
                .submitLabel(.search)
                .onSubmit { nav.submit(query) }
            Button("Search") { nav.submit(query) }
            Button("Paste a Google Maps or Waze link") { paste() }
            ForEach(nav.results) { place in
                Button {
                    nav.selected = place
                } label: {
                    VStack(alignment: .leading) {
                        Text(place.name).foregroundStyle(.primary)
                        Text(place.detail).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .disabled(nav.busy)
    }

    private func trip(to place: Destination) -> some View {
        Section("Go to") {
            Text(place.name).font(.headline)
            Map(initialPosition: .region(MKCoordinateRegion(center: place.coordinate,
                                                            latitudinalMeters: 800,
                                                            longitudinalMeters: 800))) {
                Marker(place.name, coordinate: place.coordinate)
            }
            .frame(height: 200)
            .id(place.id)
            Picker("Travel by", selection: $nav.mode) {
                ForEach(TravelMode.allCases) { mode in
                    Text(mode.label).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            Button("Start navigation") { nav.start(demo: false) }
            Button("Demo ride (test without moving)") { nav.start(demo: true) }
            Button("Open in Google Maps") { openGoogle(place) }
            Button("Open in Waze") { openWaze(place) }
        }
        .disabled(nav.busy)
    }

    private var band: some View {
        Section("Mi Band") {
            Button("Send test alert in 5 seconds") {
                let title = arrows ? "→ RIGHT 200 m" : "RIGHT 200 m"
                BandNotifier.shared.send(title: title, body: "Test Road · 1.2 km left", delay: 5)
                nav.message = "Lock the iPhone now and watch the band."
            }
            Toggle("Arrow symbols", isOn: $arrows)
        }
    }

    private var music: some View {
        Section("Music on the iPhone") {
            Button("Open Spotify") { open("spotify://", failure: "Spotify isn't installed.") }
            Button("Open Apple Music") { open("music://", failure: "Apple Music isn't installed.") }
            Text("Start a song, then use the Music screen on the band to pause, skip and change the volume.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private func paste() {
        if let text = UIPasteboard.general.string ?? UIPasteboard.general.url?.absoluteString {
            nav.importText(text)
        } else {
            nav.message = "Nothing to paste. Copy the link in Google Maps or Waze first."
        }
    }

    private func openGoogle(_ place: Destination) {
        let travel: String
        switch nav.mode {
        case .car: travel = "driving"
        case .bike: travel = "bicycling"
        case .walk: travel = "walking"
        }
        let point = "\(place.coordinate.latitude),\(place.coordinate.longitude)"
        open("https://www.google.com/maps/dir/?api=1&destination=\(point)&travelmode=\(travel)",
             failure: "Couldn't open Google Maps.")
    }

    private func openWaze(_ place: Destination) {
        let point = "\(place.coordinate.latitude),\(place.coordinate.longitude)"
        open("https://waze.com/ul?ll=\(point)&navigate=yes", failure: "Couldn't open Waze.")
    }

    private func open(_ address: String, failure: String) {
        guard let url = URL(string: address) else { return }
        openURL(url) { accepted in
            if !accepted { nav.message = failure }
        }
    }
}

import MapKit
import SwiftUI

struct WaypointPlanner: View {
    @Environment(\.dismiss) private var dismiss
    let centre: CLLocationCoordinate2D
    @Binding var waypoints: [RideWaypoint]
    let setDestination: ((RideWaypoint) -> Void)?
    @State private var query = ""
    @State private var results: [MKMapItem] = []
    @State private var searching = false
    @State private var searchMessage: String?
    @State private var pin: RideWaypoint?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack {
                        TextField("Address or place", text: $query)
                            .submitLabel(.search)
                            .onSubmit(findPlaces)
                        Button("Search", systemImage: "magnifyingglass", action: findPlaces)
                            .labelStyle(.iconOnly)
                            .disabled(searching || query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    if searching { ProgressView() }
                    if let searchMessage { Text(searchMessage).font(.caption).foregroundStyle(.secondary) }
                    ForEach(results.indices, id: \.self) { index in
                        let result = results[index]
                        Button {
                            pin = RideWaypoint(name: result.name ?? query, point: RoutePoint(result.location.coordinate))
                        } label: {
                            VStack(alignment: .leading) {
                                Text(result.name ?? "Place")
                                if let address = result.address?.fullAddress {
                                    Text(address).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                    if let pin {
                        Text(pin.name).font(.subheadline)
                        HStack {
                            Button("Add waypoint", systemImage: "plus") {
                                waypoints.append(pin)
                                self.pin = nil
                                results = []
                                query = ""
                            }
                            if let setDestination {
                                Button("Set destination", systemImage: "flag") {
                                    setDestination(pin)
                                    dismiss()
                                }
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                } header: {
                    Text("Add by address")
                } footer: {
                    Text("Touch and hold on the main map to add a waypoint at that spot.")
                }

                if !waypoints.isEmpty {
                    Section("Waypoints in ride order") {
                        ForEach(waypoints) { waypoint in
                            Label(waypoint.name, systemImage: "mappin.circle")
                        }
                        .onDelete { waypoints.remove(atOffsets: $0) }
                        .onMove { waypoints.move(fromOffsets: $0, toOffset: $1) }
                    }
                }
            }
            .navigationTitle("Waypoints")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { EditButton() }
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }

    private func findPlaces() {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !searching, !text.isEmpty else { return }
        searching = true
        searchMessage = nil
        Task {
            defer { searching = false }
            let request = MKLocalSearch.Request()
            request.naturalLanguageQuery = text
            request.region = MKCoordinateRegion(center: centre, latitudinalMeters: 30000, longitudinalMeters: 30000)
            do {
                results = Array(try await MKLocalSearch(request: request).start().mapItems.prefix(5))
                if results.isEmpty { searchMessage = "No matching places." }
            } catch {
                results = []
                searchMessage = error.localizedDescription
            }
        }
    }
}

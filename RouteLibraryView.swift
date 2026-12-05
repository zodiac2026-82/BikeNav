import MapKit
import SwiftUI

struct RouteLibraryView: View {
    @Environment(\.dismiss) private var dismiss
    let routes: [SavedRideRoute]
    let open: (SavedRideRoute) -> Void
    let add: (SavedRideRoute) throws -> Void
    let remove: (IndexSet) throws -> Void
    @State private var importing = false
    @State private var exporting = false
    @State private var export: GPXRouteDocument?
    @State private var filename = "BikeNav route"
    @State private var error: String?

    var body: some View {
        NavigationStack {
            List {
                if routes.isEmpty {
                    ContentUnavailableView("No saved routes", systemImage: "point.topleft.down.to.point.bottomright.curvepath")
                }
                ForEach(routes) { route in
                    Button {
                        open(route)
                        dismiss()
                    } label: {
                        VStack(alignment: .leading) {
                            Text(route.name).foregroundStyle(.primary)
                            Text("\((route.distance / 1000).formatted(.number.precision(.fractionLength(1)))) km")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .swipeActions(edge: .leading, allowsFullSwipe: false) {
                        Button("Export GPX", systemImage: "square.and.arrow.up") { exportRoute(route) }
                    }
                    .contextMenu {
                        Button("Export GPX", systemImage: "square.and.arrow.up") { exportRoute(route) }
                    }
                }
                .onDelete { offsets in
                    do { try remove(offsets) } catch { self.error = error.localizedDescription }
                }
            }
            .navigationTitle("Saved routes")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Import GPX") { importing = true }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.bikeNavGPX, .xml]) { result in
                do {
                    let route = try GPXRouteReader.importRoute(from: result.get())
                    try add(route)
                    open(route)
                    dismiss()
                } catch {
                    self.error = error.localizedDescription
                }
            }
            .fileExporter(isPresented: $exporting, document: export, contentType: .bikeNavGPX,
                          defaultFilename: filename) { result in
                if case let .failure(error) = result { self.error = error.localizedDescription }
            }
            .alert("Saved routes", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("OK") { error = nil }
            } message: {
                Text(error ?? "")
            }
        }
    }

    private func exportRoute(_ route: SavedRideRoute) {
        export = GPXRouteDocument(route: route)
        filename = route.name.replacingOccurrences(of: "/", with: "-")
        exporting = true
    }
}

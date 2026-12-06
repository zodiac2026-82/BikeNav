import MapKit
import SwiftUI

struct RouteLibraryView: View {
    @Environment(\.dismiss) private var dismiss
    let routes: [SavedRideRoute]
    let offlineIDs: Set<UUID>
    let downloads: [UUID: String]
    let open: (SavedRideRoute, Bool) -> Void
    let add: (SavedRideRoute) throws -> Void
    let remove: (IndexSet) throws -> Void
    let download: (SavedRideRoute) async throws -> Void
    let removeDownload: (SavedRideRoute) throws -> Void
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
                    routeRow(route)
                    .deleteDisabled(downloads[route.id] != nil)
                    .swipeActions(edge: .leading, allowsFullSwipe: false) {
                        Button("Export GPX", systemImage: "square.and.arrow.up") { exportRoute(route) }
                    }
                    .contextMenu {
                        Button("Export GPX", systemImage: "square.and.arrow.up") { exportRoute(route) }
                        if offlineIDs.contains(route.id) {
                            Button("Open original route", systemImage: "map") {
                                open(route, false)
                                dismiss()
                            }
                            Button("Remove offline download", systemImage: "trash", role: .destructive) {
                                do { try removeDownload(route) } catch { self.error = error.localizedDescription }
                            }
                        }
                    }
                }
                .onDelete { offsets in
                    do { try remove(offsets) } catch { self.error = error.localizedDescription }
                }
                if !routes.isEmpty {
                    Text("Offline copies of Apple Maps rides use OpenStreetMap and may take a different path. The Apple Maps background and elevation require map data.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .listRowBackground(Color.clear)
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
                    open(route, false)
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

    private func routeRow(_ route: SavedRideRoute) -> some View {
        let downloaded = offlineIDs.contains(route.id)
        let progress = downloads[route.id]
        return HStack(spacing: 16) {
            Button {
                open(route, downloaded)
                dismiss()
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(route.name)
                    Text("\((route.distance / 1000).formatted(.number.precision(.fractionLength(1)))) km")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if let progress {
                        Text(progress)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else if downloaded {
                        Label(route.usesOpenStreetMap || route.fixedTrack ? "Available offline" : "OSM version available offline",
                              systemImage: "checkmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(Color.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if progress != nil {
                ProgressView()
                    .accessibilityLabel("Preparing offline route")
            } else if !downloaded {
                Button("Download for offline use", systemImage: "arrow.down.circle") {
                    Task {
                        do { try await download(route) } catch { self.error = error.localizedDescription }
                    }
                }
                .labelStyle(.iconOnly)
                .font(.title2)
                .buttonStyle(.borderless)
            }
        }
    }

    private func exportRoute(_ route: SavedRideRoute) {
        export = GPXRouteDocument(route: route)
        filename = route.name.replacingOccurrences(of: "/", with: "-")
        exporting = true
    }
}

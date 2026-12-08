import MapKit
import SwiftUI

struct FinishedRideView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let ride: RideRecord
    let save: () throws -> Void
    @State private var saveError: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                RideSummaryContent(ride: ride)
            }
            .navigationTitle("Ride summary")
            .navigationBarTitleDisplayMode(.inline)
            .safeAreaInset(edge: .bottom) {
                let layout = dynamicTypeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 10))
                layout {
                    Button(role: .destructive) {
                        dismiss()
                    } label: {
                        Text("Discard ride").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)

                    Button {
                        do {
                            try save()
                            dismiss()
                        } catch {
                            saveError = error.localizedDescription
                        }
                    } label: {
                        Text("Save ride").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                }
                .controlSize(.large)
                .padding()
                .background(.regularMaterial)
            }
            .alert("Couldn’t save ride", isPresented: Binding(
                get: { saveError != nil }, set: { if !$0 { saveError = nil } }
            )) {
                Button("OK") { saveError = nil }
            } message: {
                Text(saveError ?? "")
            }
        }
        .interactiveDismissDisabled()
    }
}

struct RideHistoryView: View {
    @Environment(\.dismiss) private var dismiss
    let rides: [RideRecord]
    let loadError: String?
    let delete: (UUID) throws -> Void
    @State private var deleting: RideRecord?
    @State private var deleteError: String?

    var body: some View {
        NavigationStack {
            List {
                if let loadError {
                    ContentUnavailableView("Ride history unavailable", systemImage: "exclamationmark.triangle",
                                           description: Text(loadError))
                } else if rides.isEmpty {
                    ContentUnavailableView("No saved rides", systemImage: "clock.arrow.circlepath",
                                           description: Text("Save a ride from its summary to see it here."))
                }
                ForEach(rides) { ride in
                    NavigationLink {
                        ScrollView {
                            RideSummaryContent(ride: ride)
                        }
                        .navigationTitle("Ride details")
                        .navigationBarTitleDisplayMode(.inline)
                    } label: {
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(ride.name).font(.headline)
                                Text(ride.start.formatted(date: .abbreviated, time: .shortened))
                                    .font(.subheadline)
                                Text("\(rideDistance(ride.distance)) · \(rideTime(ride.elapsedTime))")
                                    .font(.subheadline)
                            }
                            .foregroundStyle(.primary)
                            .frame(maxWidth: .infinity, alignment: .leading)

                            if !ride.segments.isEmpty {
                                RideTrackPreview(ride: ride, displaySize: RouteThumbnail.size)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                    .swipeActions(allowsFullSwipe: false) {
                        Button("Delete", systemImage: "trash", role: .destructive) { deleting = ride }
                    }
                }
            }
            .navigationTitle("Ride history")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .confirmationDialog("Delete this ride?", isPresented: Binding(
                get: { deleting != nil }, set: { if !$0 { deleting = nil } }
            ), titleVisibility: .visible, presenting: deleting) { ride in
                Button("Delete ride", role: .destructive) {
                    do { try delete(ride.id) } catch { deleteError = error.localizedDescription }
                    deleting = nil
                }
            }
            .alert("Couldn’t delete ride", isPresented: Binding(
                get: { deleteError != nil }, set: { if !$0 { deleteError = nil } }
            )) {
                Button("OK") { deleteError = nil }
            } message: {
                Text(deleteError ?? "")
            }
        }
    }
}

private struct RideSummaryContent: View {
    let ride: RideRecord

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 4) {
                Text(ride.name).font(.title2.bold())
                Text(ride.start.formatted(date: .abbreviated, time: .shortened))
                    .foregroundStyle(.secondary)
                Label(ride.arrived ? "Destination reached" : "Ended manually",
                      systemImage: ride.arrived ? "checkmark.circle.fill" : "stop.circle")
                    .foregroundStyle(.secondary)
            }

            RideTrackPreview(ride: ride)
                .frame(maxWidth: .infinity)

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 135), spacing: 10)], spacing: 10) {
                metric("Distance ridden", value: rideDistance(ride.distance))
                metric("Elapsed time", value: rideTime(ride.elapsedTime))
                metric("Moving time", value: rideTime(ride.movingTime))
                metric("Average moving speed", value: speed(ride.averageMovingSpeed))
                metric("Top speed", value: speed(ride.topSpeed))
            }
        }
        .frame(maxWidth: 560, alignment: .leading)
        .padding(16)
        .frame(maxWidth: .infinity)
    }

    private func metric(_ label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(value).font(.title3.bold()).monospacedDigit()
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
        .accessibilityElement(children: .combine)
    }

    private func speed(_ metresPerSecond: CLLocationSpeed?) -> String {
        guard let metresPerSecond else { return "—" }
        return "\((metresPerSecond * 3.6).formatted(.number.precision(.fractionLength(1)))) km/h"
    }
}

private struct RideTrackPreview: View {
    let segments: [MKPolyline]
    let bounds: MKMapRect
    let displaySize: CGSize
    @State private var snapshot: MKMapSnapshotter.Snapshot?

    init(ride: RideRecord, displaySize: CGSize = CGSize(width: 288, height: 148)) {
        self.displaySize = displaySize
        let segments = ride.segments.map { segment in
            let coordinates = segment.map(\.coordinate)
            return MKPolyline(coordinates: coordinates, count: coordinates.count)
        }
        self.segments = segments
        bounds = segments.reduce(.null) { area, line in area.union(line.boundingMapRect) }
    }

    var body: some View {
        if segments.isEmpty {
            Label("No GPS track recorded", systemImage: "location.slash")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .padding()
        } else {
            RouteThumbnail(segments: segments, bounds: bounds, snapshot: snapshot, displaySize: displaySize)
                .accessibilityHidden(false)
                .accessibilityElement()
                .accessibilityLabel("Map of the route ridden")
                .task {
                    guard snapshot == nil else { return }
                    snapshot = try? await RouteThumbnail.makeSnapshot(bounds: bounds, size: displaySize)
                }
        }
    }
}

private func rideDistance(_ metres: Double) -> String {
    "\((metres / 1000).formatted(.number.precision(.fractionLength(1)))) km"
}

private func rideTime(_ seconds: TimeInterval) -> String {
    Duration.seconds(seconds).formatted(.time(pattern: seconds >= 3600 ? .hourMinuteSecond : .minuteSecond))
}
